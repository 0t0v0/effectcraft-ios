//! Native Rust <-> Apple Vision Auto Roto Tracking bridge & fallback temporal tracker.
//!
//! Integrates directly with EffectCraft's real `ec.matte.rotobrush` effect (`TrackCache`,
//! `RotoData`, Refine Edge matting, Reduce Chatter temporal stabilization, and Edge Color
//! Decontamination) so tracked mattes render identically in Metal/CPU preview, timeline
//! playback, final video export, and saved `.ecproj` projects.

use std::collections::BTreeMap;
use std::time::Instant;

use effectcraft_effects::Params;
use effectcraft_effects::roto::{self as fx, Stroke, StrokeKind, TrackCache, TrackFrame};
use effectcraft_engine::Session;
use effectcraft_project::build::Ids;
use effectcraft_project::{Comp, GroupKind, ItemId, Layer, LayerId, PropGroup, Value as KV};
use effectcraft_render::{EvalCtx, RenderOpts, Renderer};
use serde_json::{Value, json};

use crate::bridge::RenderedFrame;

fn is_roto_group(g: &PropGroup) -> bool {
    matches!(&g.kind, GroupKind::Effect { effect, .. } if effect == fx::ID)
}

fn flatten_static_params(g: &PropGroup) -> Params {
    effectcraft_effects::flatten_params(g, &mut |p| p.value.clone())
}

fn comp_layer_size(s: &Session, comp: &Comp, layer: &Layer) -> [f64; 2] {
    effectcraft_render::effect_bounds(&s.project, comp, layer).0
}

fn layer_frame_limits(comp: &Comp, layer: &Layer) -> [i64; 2] {
    let fps = comp.frame_rate.as_f64().max(1e-6);
    let lo = layer.layer_time(layer.in_point.max(effectcraft_time::Tick::ZERO)).seconds();
    let hi = layer.layer_time(layer.out_point.min(comp.duration)).seconds();
    let a = fx::frame_of(lo, fps);
    let b = (fx::frame_of(hi, fps) - 1).max(a);
    [a, b]
}

fn resolve_target_layer(s: &Session, layer_id: u64) -> Result<(ItemId, LayerId), String> {
    let cid = s.active_comp_id().ok_or_else(|| "no active composition".to_string())?;
    let comp = s.project.comp(cid).ok_or_else(|| "active composition missing".to_string())?;
    let lid = if layer_id != 0 {
        LayerId(layer_id)
    } else if let Some(&sel) = s.state.selected_layers.first() {
        sel
    } else {
        comp.layers
            .iter()
            .find(|l| l.has_video() && !l.switches.adjustment)
            .map(|l| l.id)
            .ok_or_else(|| "no eligible video/solid layer selected".to_string())?
    };
    let layer = comp.layer(lid).ok_or_else(|| format!("layer {} not found", lid.0))?;
    if !layer.has_video() || layer.switches.adjustment || layer.effects().is_none() {
        return Err("Auto Roto Tracking requires a footage, solid, or composition layer".into());
    }
    Ok((cid, lid))
}

#[inline]
fn linear_to_srgb_u8(v: f32) -> u8 {
    let c = v.clamp(0.0, 1.0);
    let s = if c <= 0.003_130_8 {
        c * 12.92
    } else {
        1.055 * c.powf(1.0 / 2.4) - 0.055
    };
    (s.clamp(0.0, 1.0) * 255.0 + 0.5) as u8
}

/// Extract clean pre-Roto RGBA8 pixels of `layer_id` at layer frame `frame_index`.
///
/// Renders only up to the effect *before* `ec.matte.rotobrush` so Vision / tracking
/// always observes the unmasked source video/solid/precomp in exact layer pixel space.
pub fn render_layer_source(s: &Session, layer_id: u64, frame_index: i64, max_side: u32) -> Result<RenderedFrame, String> {
    let t0 = Instant::now();
    let (cid, lid) = resolve_target_layer(s, layer_id)?;
    let comp = s.project.comp(cid).ok_or_else(|| "active composition missing".to_string())?;
    let layer = comp.layer(lid).ok_or_else(|| "layer missing".to_string())?;

    let size = comp_layer_size(s, comp, layer);
    let effect_index = layer
        .effects()
        .map(|fxg| fxg.groups().position(is_roto_group).unwrap_or_else(|| fxg.groups().count()))
        .unwrap_or(0);

    let comp_tick = layer.comp_time(comp.frame_rate.tick_of(frame_index));
    let mut renderer = Renderer::new(&s.project, s.footage.as_ref(), RenderOpts { scale: 1.0, ..Default::default() });
    renderer.expr = s.expr.as_deref();
    renderer.cache = Some(&s.layer_cache);
    let ctx = EvalCtx { expr: s.expr.as_deref(), ..EvalCtx::new(&s.project, cid, comp, comp_tick) };

    let buf = renderer
        .layer_input(&ctx, layer, effect_index)
        .ok_or_else(|| format!("layer {} produced no source pixels at frame {}", lid.0, frame_index))?;

    let img = fx::layer_grid(&buf, size);
    let src_w = img.width as usize;
    let src_h = img.height as usize;
    if src_w == 0 || src_h == 0 {
        return Err("empty source layer image".into());
    }

    // Optional aspect-preserving downscale for fast Vision inference / thermal safety
    let (out_w, out_h) = if max_side > 0 && (src_w.max(src_h) as u32) > max_side {
        let scale = max_side as f64 / (src_w.max(src_h) as f64);
        (((src_w as f64) * scale).round().max(1.0) as usize, ((src_h as f64) * scale).round().max(1.0) as usize)
    } else {
        (src_w, src_h)
    };

    let mut rgba = vec![0u8; out_w * out_h * 4];
    for y in 0..out_h {
        let sy = ((y as f64 + 0.5) * src_h as f64 / out_h as f64).floor().clamp(0.0, (src_h - 1) as f64) as usize;
        for x in 0..out_w {
            let sx = ((x as f64 + 0.5) * src_w as f64 / out_w as f64).floor().clamp(0.0, (src_w - 1) as f64) as usize;
            let px = img.data[sy * src_w + sx];
            // Unpremultiply straight RGB for Vision segmentation clarity
            let a = px[3].clamp(0.0, 1.0);
            let (r, g, b) = if a > 1e-4 {
                ((px[0] / a).clamp(0.0, 1.0), (px[1] / a).clamp(0.0, 1.0), (px[2] / a).clamp(0.0, 1.0))
            } else {
                (0.0, 0.0, 0.0)
            };
            let idx = (y * out_w + x) * 4;
            rgba[idx] = linear_to_srgb_u8(r);
            rgba[idx + 1] = linear_to_srgb_u8(g);
            rgba[idx + 2] = linear_to_srgb_u8(b);
            rgba[idx + 3] = (a * 255.0 + 0.5) as u8;
        }
    }

    Ok(RenderedFrame {
        width: out_w as u32,
        height: out_h as u32,
        rgba,
        render_ms: t0.elapsed().as_secs_f64() * 1000.0,
        used_gpu: false,
    })
}

/// Query layer Roto metadata, frame limits, current layer frame, and per-frame tracking trust.
pub fn layer_roto_info(s: &Session, layer_id: u64) -> Result<Value, String> {
    let (cid, lid) = resolve_target_layer(s, layer_id)?;
    let comp = s.project.comp(cid).ok_or_else(|| "active composition missing".to_string())?;
    let layer = comp.layer(lid).ok_or_else(|| "layer missing".to_string())?;
    let size = comp_layer_size(s, comp, layer);
    let fps = comp.frame_rate.as_f64().max(1e-6);
    let limits = layer_frame_limits(comp, layer);
    let cur_frame = fx::frame_of(layer.layer_time(s.time_of(cid)).seconds(), fps).clamp(limits[0], limits[1]);

    let roto_group = layer.effects().and_then(|fxg| fxg.groups().find(|g| is_roto_group(g)));
    let mut tracked_frames = serde_json::Map::new();
    let mut effect_uid: Option<u64> = None;
    let mut frozen = false;
    let mut span: Option<[i64; 2]> = None;

    if let Some(g) = roto_group {
        effect_uid = Some(g.uid);
        let ps = flatten_static_params(g);
        frozen = fx::is_frozen(&ps);
        let d = fx::data(&ps);
        if !d.is_empty() {
            span = Some(d.span);
        }
        let chain = fx::Chain::new(&ps, size, fps, 1.0);
        for &f in chain.keys.keys() {
            if let Some(tr) = chain.trust_at(f) {
                tracked_frames.insert(f.to_string(), json!({"confidence": tr.confidence, "occluded": tr.occluded}));
            }
        }
    }

    Ok(json!({
        "layer": lid.0,
        "size": size,
        "grid": fx::frozen_grid(size),
        "fps": fps,
        "frameLimits": limits,
        "currentFrame": cur_frame,
        "effectUid": effect_uid,
        "frozen": frozen,
        "span": span,
        "trackedFrames": tracked_frames,
    }))
}

/// Zero-dependency RFC-4648 base64 decoder (keeps Cargo.toml / Cargo.lock untouched).
fn decode_base64(input: &str) -> Result<Vec<u8>, String> {
    let mut out = Vec::with_capacity(input.len() * 3 / 4);
    let mut buf: u32 = 0;
    let mut bits: u8 = 0;
    for b in input.bytes() {
        let val = match b {
            b'A'..=b'Z' => b - b'A',
            b'a'..=b'z' => b - b'a' + 26,
            b'0'..=b'9' => b - b'0' + 52,
            b'+' => 62,
            b'/' => 63,
            b'=' | b'\n' | b'\r' | b' ' | b'\t' => continue,
            _ => return Err("invalid base64 byte in matte payload".into()),
        };
        buf = (buf << 6) | (val as u32);
        bits += 6;
        if bits >= 8 {
            bits -= 8;
            out.push(((buf >> bits) & 0xFF) as u8);
        }
    }
    Ok(out)
}

fn resample_plane_u8(src: &[u8], sw: usize, sh: usize, dw: usize, dh: usize) -> Vec<u8> {
    if sw == dw && sh == dh {
        return src.to_vec();
    }
    if sw == 0 || sh == 0 || dw == 0 || dh == 0 {
        return vec![0; dw * dh];
    }
    let mut out = vec![0u8; dw * dh];
    for y in 0..dh {
        let fy = (y as f64 + 0.5) * (sh as f64) / (dh as f64) - 0.5;
        let y0 = (fy.floor().clamp(0.0, (sh - 1) as f64)) as usize;
        let y1 = (y0 + 1).min(sh - 1);
        let wy = (fy - y0 as f64).clamp(0.0, 1.0);
        for x in 0..dw {
            let fx = (x as f64 + 0.5) * (sw as f64) / (dw as f64) - 0.5;
            let x0 = (fx.floor().clamp(0.0, (sw - 1) as f64)) as usize;
            let x1 = (x0 + 1).min(sw - 1);
            let wx = (fx - x0 as f64).clamp(0.0, 1.0);
            let v00 = src[y0 * sw + x0] as f64;
            let v10 = src[y0 * sw + x1] as f64;
            let v01 = src[y1 * sw + x0] as f64;
            let v11 = src[y1 * sw + x1] as f64;
            let top = v00 * (1.0 - wx) + v10 * wx;
            let bot = v01 * (1.0 - wx) + v11 * wx;
            out[y * dw + x] = (top * (1.0 - wy) + bot * wy).round().clamp(0.0, 255.0) as u8;
        }
    }
    out
}

/// Generate a thin adaptive Refine Edge band around foreground boundaries (hair & fine detail).
fn auto_refine_band(matte: &[u8], w: usize, h: usize, radius: usize) -> Vec<u8> {
    let mut band = vec![0u8; w * h];
    if radius == 0 || w < 3 || h < 3 {
        return band;
    }
    let r = radius.min(8) as isize;
    for y in 0..h {
        for x in 0..w {
            let v = matte[y * w + x];
            // Soft alpha pixel already belongs in refine band
            if v > 12 && v < 243 {
                band[y * w + x] = 255;
                continue;
            }
            let is_fg = v >= 128;
            let mut near_edge = false;
            'outer: for dy in -r..=r {
                let ny = y as isize + dy;
                if ny < 0 || ny >= h as isize {
                    continue;
                }
                for dx in -r..=r {
                    let nx = x as isize + dx;
                    if nx < 0 || nx >= w as isize {
                        continue;
                    }
                    let nv = matte[ny as usize * w + nx as usize] >= 128;
                    if nv != is_fg {
                        near_edge = true;
                        break 'outer;
                    }
                }
            }
            if near_edge {
                band[y * w + x] = 255;
            }
        }
    }
    band
}

/// Inject per-frame tracked mattes (from Apple Vision or Rust tracker) directly into the
/// layer's `ec.matte.rotobrush` `TrackCache` as a single undoable transaction.
pub fn apply_tracked_mattes(s: &mut Session, payload: Value) -> Result<Value, String> {
    let layer_id = payload.get("layer").and_then(Value::as_u64).unwrap_or(0);
    let (cid, lid) = resolve_target_layer(s, layer_id)?;
    let (size, fps, limits) = {
        let comp = s.project.comp(cid).ok_or_else(|| "active composition missing".to_string())?;
        let layer = comp.layer(lid).ok_or_else(|| "layer missing".to_string())?;
        (comp_layer_size(s, comp, layer), comp.frame_rate.as_f64().max(1e-6), layer_frame_limits(comp, layer))
    };

    let src_w = payload.get("width").and_then(Value::as_u64).unwrap_or(size[0].round().max(1.0) as u64) as usize;
    let src_h = payload.get("height").and_then(Value::as_u64).unwrap_or(size[1].round().max(1.0) as u64) as usize;
    let frames_in = payload
        .get("frames")
        .and_then(Value::as_array)
        .ok_or_else(|| "missing `frames` array".to_string())?;
    if frames_in.is_empty() {
        return Err("`frames` array must not be empty".into());
    }

    let [gw, gh] = fx::frozen_grid(size);
    let replace_all = payload.get("replaceAll").and_then(Value::as_bool).unwrap_or(false);
    let refine_radius = payload.get("refineBandRadius").and_then(Value::as_u64).unwrap_or(2) as usize;
    let seed_pt = payload
        .get("seedPoint")
        .and_then(Value::as_array)
        .and_then(|a| Some([a.first()?.as_f64()?, a.get(1)?.as_f64()?]))
        .unwrap_or([size[0] * 0.5, size[1] * 0.5]);

    // Decode all incoming frame mattes before mutating project state
    struct DecodedFrame {
        frame: i64,
        track_frame: TrackFrame,
        confidence: f32,
        occluded: bool,
    }
    let mut decoded: Vec<DecodedFrame> = Vec::with_capacity(frames_in.len());
    let mut min_f = i64::MAX;
    let mut max_f = i64::MIN;

    for item in frames_in {
        let f = item.get("frame").and_then(Value::as_i64).ok_or_else(|| "frame entry missing `frame`".to_string())?;
        let matte_b64 = item
            .get("matteB64")
            .and_then(Value::as_str)
            .ok_or_else(|| format!("frame {f} missing `matteB64`"))?;
        let raw_matte = decode_base64(matte_b64)?;
        if raw_matte.len() != src_w * src_h {
            return Err(format!("frame {f} matte size mismatch: got {}, expected {}", raw_matte.len(), src_w * src_h));
        }
        let matte_grid = resample_plane_u8(&raw_matte, src_w, src_h, gw, gh);
        let band_grid = if let Some(rb64) = item.get("refineB64").and_then(Value::as_str).filter(|x| !x.is_empty()) {
            let raw_band = decode_base64(rb64)?;
            if raw_band.len() == src_w * src_h {
                resample_plane_u8(&raw_band, src_w, src_h, gw, gh)
            } else {
                auto_refine_band(&matte_grid, gw, gh, refine_radius)
            }
        } else {
            auto_refine_band(&matte_grid, gw, gh, refine_radius)
        };

        let confidence = item.get("confidence").and_then(Value::as_f64).unwrap_or(1.0).clamp(0.0, 1.0) as f32;
        let occluded = item.get("occluded").and_then(Value::as_bool).unwrap_or(false);

        // `FrameSeg.matte` and `FrameSeg.refine` are binary 0/1 planes in EffectCraft (`refine::matte_alpha`
        // converts matte u8 directly to f32 without dividing by 255!). Encode 0/1 via `fx::freeze_frame`.
        let binary_matte_scaled: Vec<f32> = matte_grid.iter().map(|&v| if v >= 128 { 1.0 / 255.0 } else { 0.0 }).collect();
        let binary_band: Vec<u8> = band_grid.iter().map(|&v| u8::from(v > 0)).collect();
        let encoded = fx::freeze_frame(&binary_matte_scaled, &binary_band);

        min_f = min_f.min(f);
        max_f = max_f.max(f);
        decoded.push(DecodedFrame {
            frame: f,
            track_frame: TrackFrame {
                m: encoded.a,
                r: encoded.b,
                fg: Default::default(),
                bg: Default::default(),
                c: confidence,
                o: occluded,
            },
            confidence,
            occluded,
        });
    }

    let base_frame = payload.get("baseFrame").and_then(Value::as_i64).unwrap_or(min_f).clamp(limits[0], limits[1]);
    let span_start = payload.get("spanStart").and_then(Value::as_i64).unwrap_or(min_f).min(min_f).clamp(limits[0], limits[1]);
    let span_end = payload.get("spanEnd").and_then(Value::as_i64).unwrap_or(max_f).max(max_f).clamp(limits[0], limits[1]);

    let merge_key = format!("auto-roto-track-{}", lid.0);

    // Step 1: Ensure `ec.matte.rotobrush` exists, unfreeze if needed, and update RotoData span + seed stroke.
    // `Session::edit` automatically computes and populates `INPUT_KEY` right after this edit!
    let (effect_uid, existing_tracked_json) = s
        .edit("Auto Roto Track", Some(&merge_key), |proj, _| {
            let mut next = proj.next_id;
            let comp = proj.comp_mut(cid).ok_or(effectcraft_engine::EngineError::NoComp)?;
            let l = comp.layer_mut(lid).ok_or_else(|| effectcraft_engine::EngineError::Other("layer missing".into()))?;
            let fxg = l.props.sub_mut("effects").ok_or_else(|| effectcraft_engine::EngineError::Other("no effects group".into()))?;

            let uid = if let Some(existing) = fxg.groups().find(|g| is_roto_group(g)) {
                existing.uid
            } else {
                let spec = effectcraft_effects::find(fx::ID).ok_or_else(|| effectcraft_engine::EngineError::Other("Roto Brush missing".into()))?;
                let g = effectcraft_effects::instantiate(spec, &mut Ids(&mut next), spec.name, size);
                let u = g.uid;
                fxg.children.push(g.into());
                u
            };

            let g = fxg.find_group_mut(uid).ok_or_else(|| effectcraft_engine::EngineError::Other("effect missing".into()))?;
            let prev_tracked = match g.get(fx::TRACKED).map(|p| &p.value) {
                Some(KV::Str(str_val)) if !str_val.is_empty() => Some(str_val.clone()),
                _ => None,
            };

            let ps = flatten_static_params(g);
            let mut d = fx::data(&ps).as_ref().clone();
            if d.is_empty() {
                d.add(
                    Stroke {
                        kind: StrokeKind::Fg,
                        frame: base_frame,
                        radius: (size[0].min(size[1]) * 0.03).clamp(3.0, 24.0),
                        points: vec![seed_pt],
                        object: 0,
                    },
                    fx::DEFAULT_SPAN,
                    limits,
                );
            }
            d.span[0] = d.span[0].min(span_start).clamp(limits[0], limits[1]);
            d.span[1] = d.span[1].max(span_end).clamp(limits[0], limits[1]);
            if let Some(pr) = g.get_mut(fx::STROKES) {
                pr.value = KV::Str(d.to_json());
            }
            // Clear stale Frozen cache when writing fresh tracked mattes
            if let Some(pr) = g.get_mut(fx::FROZEN) {
                pr.value = KV::Str(String::new());
            }
            proj.next_id = proj.next_id.max(next);
            Ok((uid, prev_tracked))
        })
        .map_err(|e| e.to_string())?;

    // Step 2: Now that `INPUT_KEY` is finalized by the engine, compute exact `tracks_key` and merge TrackCache!
    let (track_cache_json, keys_to_forget, total_tracked_frames) = {
        let comp = s.project.comp(cid).ok_or_else(|| "active composition missing".to_string())?;
        let layer = comp.layer(lid).ok_or_else(|| "layer missing".to_string())?;
        let g = layer.props.find_group(effect_uid).ok_or_else(|| "roto effect missing".to_string())?;
        let ps = flatten_static_params(g);
        let d = fx::data(&ps);
        let seed = fx::seed(&ps, size, fps);
        let chain_keys = d.chain_keys(seed);

        let mut frames_map: BTreeMap<i64, TrackFrame> = if !replace_all {
            existing_tracked_json
                .as_deref()
                .and_then(TrackCache::from_json)
                .filter(|prev| prev.size == [gw, gh])
                .map(|prev| prev.frames)
                .unwrap_or_default()
        } else {
            BTreeMap::new()
        };

        for item in &decoded {
            frames_map.insert(item.frame, item.track_frame.clone());
        }

        let total = frames_map.len();
        let cache = TrackCache {
            key: fx::tracks_key(&chain_keys),
            // Use "classical" so `saved_for()` matches `fx::seed()` on every platform & after `.ecproj` reload!
            model: "classical".to_string(),
            size: [gw, gh],
            frames: frames_map,
            objects: BTreeMap::new(),
        };
        let keys: Vec<u64> = chain_keys.values().copied().collect();
        (cache.to_json(), keys, total)
    };

    // Step 3: Commit TrackCache in a merged edit (collapses into the single undo step above!)
    s.edit("Auto Roto Track", Some(&merge_key), |proj, _| {
        let comp = proj.comp_mut(cid).ok_or(effectcraft_engine::EngineError::NoComp)?;
        let l = comp.layer_mut(lid).ok_or_else(|| effectcraft_engine::EngineError::Other("layer missing".into()))?;
        let g = l.props.find_group_mut(effect_uid).ok_or_else(|| effectcraft_engine::EngineError::Other("effect missing".into()))?;
        if let Some(pr) = g.get_mut(fx::TRACKED) {
            pr.value = KV::Str(track_cache_json);
        }
        Ok(())
    })
    .map_err(|e| e.to_string())?;

    // Purge cached mattes (including tracked_key entries) & rendered layers so manual corrections take effect immediately
    fx::forget(keys_to_forget);
    fx::purge();
    s.layer_cache.clear();

    let avg_conf: f32 = if decoded.is_empty() {
        0.0
    } else {
        decoded.iter().map(|d| d.confidence).sum::<f32>() / (decoded.len() as f32)
    };
    let occluded_count = decoded.iter().filter(|d| d.occluded).count();

    Ok(json!({
        "layer": lid.0,
        "effectUid": effect_uid,
        "grid": [gw, gh],
        "updatedFrames": decoded.len(),
        "totalTrackedFrames": total_tracked_frames,
        "span": [span_start, span_end],
        "averageConfidence": avg_conf,
        "occludedFrames": occluded_count,
    }))
}

// MARK: - Pure-Rust Appearance + Motion Object Tracker (Fallback & Cross-Platform Validation)

fn encode_base64(bytes: &[u8]) -> String {
    const TABLE: &[u8; 64] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    let mut out = String::with_capacity((bytes.len() + 2) / 3 * 4);
    let mut i = 0;
    while i + 3 <= bytes.len() {
        let n = ((bytes[i] as u32) << 16) | ((bytes[i + 1] as u32) << 8) | (bytes[i + 2] as u32);
        out.push(TABLE[((n >> 18) & 63) as usize] as char);
        out.push(TABLE[((n >> 12) & 63) as usize] as char);
        out.push(TABLE[((n >> 6) & 63) as usize] as char);
        out.push(TABLE[(n & 63) as usize] as char);
        i += 3;
    }
    let rem = bytes.len() - i;
    if rem == 1 {
        let n = (bytes[i] as u32) << 16;
        out.push(TABLE[((n >> 18) & 63) as usize] as char);
        out.push(TABLE[((n >> 12) & 63) as usize] as char);
        out.push('=');
        out.push('=');
    } else if rem == 2 {
        let n = ((bytes[i] as u32) << 16) | ((bytes[i + 1] as u32) << 8);
        out.push(TABLE[((n >> 18) & 63) as usize] as char);
        out.push(TABLE[((n >> 12) & 63) as usize] as char);
        out.push(TABLE[((n >> 6) & 63) as usize] as char);
        out.push('=');
    }
    out
}

fn color_dist_sq(a: [f32; 3], b: [f32; 3]) -> f32 {
    let dr = a[0] - b[0];
    let dg = a[1] - b[1];
    let db = a[2] - b[2];
    dr * dr + dg * dg + db * db
}

fn matte_centroid_area(matte: &[u8], w: usize, h: usize) -> Option<(f64, f64, usize)> {
    let mut sx = 0.0;
    let mut sy = 0.0;
    let mut count = 0usize;
    for y in 0..h {
        for x in 0..w {
            if matte[y * w + x] >= 128 {
                sx += x as f64;
                sy += y as f64;
                count += 1;
            }
        }
    }
    if count == 0 { None } else { Some((sx / count as f64, sy / count as f64, count)) }
}

/// Extract the largest connected component near `(cx, cy)` (or containing the seed pixel)
/// from a color-affinity foreground mask, supporting scale, rotation, translation, and reappearance.
fn segment_frame_by_appearance(
    rgba: &[u8],
    w: usize,
    h: usize,
    fg_color: [f32; 3],
    bg_color: [f32; 3],
    expected_center: (f64, f64),
    expected_area: usize,
    search_radius: f64,
) -> (Vec<u8>, f32, bool) {
    let mut cand = vec![false; w * h];
    for i in 0..(w * h) {
        let p = [rgba[i * 4] as f32 / 255.0, rgba[i * 4 + 1] as f32 / 255.0, rgba[i * 4 + 2] as f32 / 255.0];
        let a = rgba[i * 4 + 3];
        if a < 16 {
            continue;
        }
        let d_fg = color_dist_sq(p, fg_color);
        let d_bg = color_dist_sq(p, bg_color);
        // Must be clearly closer to foreground appearance than background AND within absolute tolerance
        if d_fg < 0.09 && d_fg < d_bg * 0.85 {
            cand[i] = true;
        }
    }

    // Connected components BFS to isolate the tracked object instance (rejecting distant distractors)
    let mut visited = vec![false; w * h];
    let mut best_comp: Vec<usize> = Vec::new();
    let mut best_score: f64 = -1.0;

    for start in 0..(w * h) {
        if !cand[start] || visited[start] {
            continue;
        }
        let mut queue = std::collections::VecDeque::new();
        let mut comp = Vec::new();
        visited[start] = true;
        queue.push_back(start);
        let mut sum_x = 0.0;
        let mut sum_y = 0.0;
        while let Some(idx) = queue.pop_front() {
            comp.push(idx);
            let x = idx % w;
            let y = idx / w;
            sum_x += x as f64;
            sum_y += y as f64;
            let nbrs = [
                (x > 0).then(|| idx - 1),
                (x + 1 < w).then(|| idx + 1),
                (y > 0).then(|| idx - w),
                (y + 1 < h).then(|| idx + w),
            ];
            for n in nbrs.into_iter().flatten() {
                if cand[n] && !visited[n] {
                    visited[n] = true;
                    queue.push_back(n);
                }
            }
        }
        if comp.len() < 8 {
            continue;
        }
        let cx = sum_x / comp.len() as f64;
        let cy = sum_y / comp.len() as f64;
        let dist = ((cx - expected_center.0).powi(2) + (cy - expected_center.1).powi(2)).sqrt();
        if dist > search_radius {
            continue;
        }
        let area_ratio = if expected_area > 0 {
            let r = comp.len() as f64 / expected_area as f64;
            r.min(1.0 / r.max(1e-4))
        } else {
            1.0
        };
        let prox = 1.0 - (dist / search_radius).clamp(0.0, 1.0);
        let score = prox * 0.55 + area_ratio * 0.45;
        if score > best_score {
            best_score = score;
            best_comp = comp;
        }
    }

    let mut matte = vec![0u8; w * h];
    if best_comp.is_empty() {
        return (matte, 0.0, true);
    }
    for idx in &best_comp {
        matte[*idx] = 255;
    }

    // Confidence combines spatial proximity, area consistency, and non-trivial coverage
    let conf = (best_score as f32).clamp(0.05, 1.0);
    let occluded = best_comp.len() < (expected_area / 12).max(8);
    (matte, if occluded { conf * 0.3 } else { conf }, occluded)
}

/// Real pure-Rust bidirectional temporal object tracker (used as fallback when Apple Vision
/// is unavailable and for real-video tracking accuracy integration tests).
pub fn auto_track_rust(s: &mut Session, payload: Value) -> Result<Value, String> {
    let layer_id = payload.get("layer").and_then(Value::as_u64).unwrap_or(0);
    let (cid, lid) = resolve_target_layer(s, layer_id)?;
    let (size, limits, current_frame) = {
        let comp = s.project.comp(cid).ok_or_else(|| "active composition missing".to_string())?;
        let layer = comp.layer(lid).ok_or_else(|| "layer missing".to_string())?;
        let fps = comp.frame_rate.as_f64().max(1e-6);
        let lim = layer_frame_limits(comp, layer);
        let cur = fx::frame_of(layer.layer_time(s.time_of(cid)).seconds(), fps).clamp(lim[0], lim[1]);
        (comp_layer_size(s, comp, layer), lim, cur)
    };

    let base_frame = payload.get("frame").and_then(Value::as_i64).unwrap_or(current_frame).clamp(limits[0], limits[1]);
    let start_frame = payload.get("startFrame").and_then(Value::as_i64).unwrap_or(limits[0]).clamp(limits[0], limits[1]);
    let end_frame = payload.get("endFrame").and_then(Value::as_i64).unwrap_or(limits[1]).clamp(limits[0], limits[1]);
    let direction = payload.get("direction").and_then(Value::as_str).unwrap_or("both");
    let point = payload
        .get("point")
        .and_then(Value::as_array)
        .and_then(|a| Some([a.first()?.as_f64()?, a.get(1)?.as_f64()?]))
        .ok_or_else(|| "missing `point` [x, y] in layer pixels".to_string())?;

    // Extract base frame to learn target object appearance (FG color vs surrounding BG color)
    let base_img = render_layer_source(s, lid.0, base_frame, 0)?;
    let w = base_img.width as usize;
    let h = base_img.height as usize;
    let px_x = (point[0] * (w as f64) / size[0].max(1.0)).round().clamp(0.0, (w - 1) as f64) as usize;
    let px_y = (point[1] * (h as f64) / size[1].max(1.0)).round().clamp(0.0, (h - 1) as f64) as usize;

    // Sample 3x3 average around clicked point as FG color
    let mut fg_sum = [0.0f32; 3];
    let mut fg_n = 0.0f32;
    for dy in -1isize..=1 {
        for dx in -1isize..=1 {
            let nx = (px_x as isize + dx).clamp(0, (w - 1) as isize) as usize;
            let ny = (px_y as isize + dy).clamp(0, (h - 1) as isize) as usize;
            let i = (ny * w + nx) * 4;
            fg_sum[0] += base_img.rgba[i] as f32 / 255.0;
            fg_sum[1] += base_img.rgba[i + 1] as f32 / 255.0;
            fg_sum[2] += base_img.rgba[i + 2] as f32 / 255.0;
            fg_n += 1.0;
        }
    }
    let fg_color = [fg_sum[0] / fg_n, fg_sum[1] / fg_n, fg_sum[2] / fg_n];

    // Sample border pixels of frame for representative background color
    let mut bg_sum = [0.0f32; 3];
    let mut bg_n = 0.0f32;
    for &(bx, by) in &[(1, 1), (w.saturating_sub(2), 1), (1, h.saturating_sub(2)), (w.saturating_sub(2), h.saturating_sub(2))] {
        let i = (by * w + bx) * 4;
        bg_sum[0] += base_img.rgba[i] as f32 / 255.0;
        bg_sum[1] += base_img.rgba[i + 1] as f32 / 255.0;
        bg_sum[2] += base_img.rgba[i + 2] as f32 / 255.0;
        bg_n += 1.0;
    }
    let bg_color = [bg_sum[0] / bg_n, bg_sum[1] / bg_n, bg_sum[2] / bg_n];

    let diag = ((w * w + h * h) as f64).sqrt();
    let (base_matte, base_conf, base_occ) = segment_frame_by_appearance(
        &base_img.rgba,
        w,
        h,
        fg_color,
        bg_color,
        (px_x as f64, px_y as f64),
        0,
        diag * 0.5,
    );
    let (base_cx, base_cy, base_area) = matte_centroid_area(&base_matte, w, h).unwrap_or((px_x as f64, px_y as f64, 64));

    let mut results: BTreeMap<i64, (Vec<u8>, f32, bool)> = BTreeMap::new();
    results.insert(base_frame, (base_matte, base_conf.max(0.95), base_occ));

    // Propagate in requested direction(s), expanding search radius smoothly after occlusion for re-acquisition!
    let mut run_pass = |frames_seq: Vec<i64>| -> Result<(), String> {
        let mut last_center = (base_cx, base_cy);
        let mut last_vel = (0.0f64, 0.0f64);
        let mut last_area = base_area;
        let mut occluded_streak = 0usize;

        for f in frames_seq {
            let img = render_layer_source(s, lid.0, f, 0)?;
            let pred = (last_center.0 + last_vel.0, last_center.1 + last_vel.1);
            // Expand search radius when recovering from occlusion to re-acquire reappearing objects
            let radius = if occluded_streak > 0 {
                (diag * 0.65).max(80.0)
            } else {
                (diag * 0.35).max(48.0)
            };
            let (matte, conf, occ) = segment_frame_by_appearance(
                &img.rgba,
                w,
                h,
                fg_color,
                bg_color,
                pred,
                last_area,
                radius,
            );
            if !occ && let Some((cx, cy, area)) = matte_centroid_area(&matte, w, h) {
                last_vel = if occluded_streak > 0 { (0.0, 0.0) } else { (cx - last_center.0, cy - last_center.1) };
                last_center = (cx, cy);
                last_area = area;
                occluded_streak = 0;
            } else {
                occluded_streak += 1;
            }
            results.insert(f, (matte, conf, occ));
        }
        Ok(())
    };

    if direction == "forward" || direction == "both" {
        if base_frame < end_frame {
            run_pass(((base_frame + 1)..=end_frame).collect())?;
        }
    }
    if direction == "backward" || direction == "both" {
        if base_frame > start_frame {
            run_pass((start_frame..base_frame).rev().collect())?;
        }
    }

    let frames_json: Vec<Value> = results
        .iter()
        .map(|(&f, (matte, conf, occ))| {
            json!({
                "frame": f,
                "matteB64": encode_base64(matte),
                "confidence": *conf,
                "occluded": *occ,
            })
        })
        .collect();

    let span_lo = results.keys().copied().min().unwrap_or(base_frame);
    let span_hi = results.keys().copied().max().unwrap_or(base_frame);

    apply_tracked_mattes(
        s,
        json!({
            "layer": lid.0,
            "width": w,
            "height": h,
            "baseFrame": base_frame,
            "spanStart": span_lo,
            "spanEnd": span_hi,
            "seedPoint": point,
            "frames": frames_json,
        }),
    )
}
