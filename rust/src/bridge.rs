//! Safe Rust session wrapper for EffectCraft on iOS.
//!
//! Wires the real EffectCraft pure-Rust engine (`effectcraft-engine`), GPU compositor
//! (`effectcraft-gpu` / `wgpu` on Apple Metal), FilmCraft decoders (`effectcraft-media`),
//! pure-Rust video/audio encoders (`effectcraft-export`), JavaScript expression engine
//! (`effectcraft-expr`), scripting (`effectcraft-script`), and WebAssembly plug-ins
//! (`effectcraft-plugin`) without desktop subprocess helpers (`effectcraft-helper-host`).

use std::path::PathBuf;
use std::sync::{Arc, Mutex, OnceLock};
use std::time::Instant;

use effectcraft_engine::project::ItemId;
use effectcraft_engine::project::render_queue::OutputFormat;
use effectcraft_engine::{ExportJob, ExportResult, Exporter, Importer, Session};
use effectcraft_project::Footage;
use effectcraft_time::Tick;
use serde_json::{Value, json};

/// Mobile-friendly footage cache ceiling (192 MiB) so iOS Jetsam does not terminate
/// the app during heavy multi-clip compositions.
const IOS_FOOTAGE_CACHE_CAP: usize = 192 * 1024 * 1024;

static CONFIG_DIR: OnceLock<PathBuf> = OnceLock::new();

/// Configure iOS sandbox paths (called once by Swift on app launch).
pub fn init_environment(config_dir: Option<&str>, fonts_dir: Option<&str>) {
    if let Some(dir) = config_dir.filter(|s| !s.is_empty()) {
        let path = PathBuf::from(dir);
        let _ = std::fs::create_dir_all(&path);
        let _ = CONFIG_DIR.set(path);
        // SAFETY: Called once during single-threaded iOS app startup before engine threads spawn.
        unsafe {
            std::env::set_var("EFFECTCRAFT_CONFIG_DIR", dir);
        }
    }
    if let Some(fonts) = fonts_dir.filter(|s| !s.is_empty()) {
        // Append iOS system font folders alongside the app bundle fonts directory so Arabic,
        // Latin, and bundled fonts resolve cleanly.
        let combined = format!("{fonts}:/System/Library/Fonts:/System/Library/Fonts/Core:/System/Library/Fonts/CoreAddition");
        // SAFETY: Called once during single-threaded iOS app startup before engine threads spawn.
        unsafe {
            std::env::set_var("EFFECTCRAFT_FONT_DIRS", combined);
        }
    }
}

struct IosMediaImporter;

impl Importer for IosMediaImporter {
    fn probe(&self, path: &str) -> Result<Footage, String> {
        effectcraft_media::probe(path).map_err(|e| e.to_string())
    }

    fn probe_with_origin(&self, path: &str, mpeg_picture_clock: bool) -> Result<Footage, String> {
        effectcraft_media::probe_with_origin(path, mpeg_picture_clock).map_err(|e| e.to_string())
    }

    #[cfg(any(unix, windows))]
    fn probe_native_indexed_video(&self, path: &str, file: std::fs::File) -> Option<Result<Footage, String>> {
        let ext = std::path::Path::new(path).extension()?.to_str()?.to_ascii_lowercase();
        if !effectcraft_media::VIDEO_EXTENSIONS.contains(&ext.as_str()) && !matches!(ext.as_str(), "mpg" | "mpeg" | "ts" | "m2ts") {
            return None;
        }
        Some(effectcraft_media::probe_relink_file(path, file).map_err(|e| e.to_string()))
    }

    #[cfg(any(unix, windows))]
    fn probe_relink(&self, path: &str, input: effectcraft_engine::PictureInput) -> Result<Footage, String> {
        let effectcraft_engine::PictureInput::File(file) = input else {
            return Err("expected a native media file".into());
        };
        effectcraft_media::probe_relink_file(path, file).map_err(|e| e.to_string())
    }

    #[cfg(any(unix, windows))]
    fn probe_picture_clock(&self, path: &str, input: effectcraft_engine::PictureInput) -> Result<Footage, String> {
        let effectcraft_engine::PictureInput::File(file) = input else {
            return Err("expected a native media file".into());
        };
        effectcraft_media::probe_picture_clock_outcome(path, file).map_err(|e| e.to_string())
    }

    #[cfg(any(unix, windows))]
    fn probe_relink_noting(&self, path: &str, input: effectcraft_engine::PictureInput, picture: bool) -> Result<(Footage, Option<String>), String> {
        let effectcraft_engine::PictureInput::File(file) = input else {
            return Err("expected a native media file".into());
        };
        effectcraft_media::probe_relink_file_noting(path, file, picture).map_err(|e| e.to_string())
    }

    fn probe_reload(&self, path: &str, picture: bool) -> Result<(Footage, Option<String>), String> {
        effectcraft_media::probe_noting_with_origin(path, picture).map_err(|e| e.to_string())
    }

    fn probe_noting(&self, path: &str) -> Result<(Footage, Option<String>), String> {
        effectcraft_media::probe_noting(path).map_err(|e| e.to_string())
    }
}

/// Pure-Rust exporter wired to `effectcraft-export` (H.264, HEVC, AV1, ProRes, WebM, GIF, PNG, WAV...).
#[derive(Default)]
struct IosExporter;

impl Exporter for IosExporter {
    fn formats(&self) -> Vec<OutputFormat> {
        effectcraft_export::available_formats()
    }

    fn supports_skip_existing(&self, settings: &effectcraft_project::render_queue::RenderSettings) -> bool {
        !settings.storage_overflow
    }

    fn export(&self, job: &ExportJob, progress: &mut dyn FnMut(u64, u64) -> bool) -> Result<ExportResult, String> {
        effectcraft_engine::render::passes::block_on(self.export_async(job, progress))
    }

    fn export_async<'a>(
        &'a self,
        job: &'a ExportJob<'a>,
        progress: &'a mut dyn FnMut(u64, u64) -> bool,
    ) -> effectcraft_engine::render_queue::LocalFuture<'a, Result<ExportResult, String>> {
        Box::pin(async move {
            let j = effectcraft_export::Job {
                project: job.project,
                footage: job.footage,
                expr: job.expr,
                accel: job.accel,
                comp: job.item.comp,
                settings: &job.item.settings,
                output: &job.item.output,
                path: job.path,
                sink: None,
                options: effectcraft_export::JobOptions {
                    strict_footage: job.strict_footage,
                    stop: job.stop,
                    log: job.item.log,
                    label: job.label.clone(),
                    staged_timeline: job.staged_timeline,
                    storage: job.storage,
                    overflow: job.project.render_prefs.overflow_folders.clone(),
                    caches: job.caches.map(|c| effectcraft_export::JobCaches { gpu: &c.gpu, cpu: &c.cpu }),
                    renderer: job.renderer,
                    object_matte_warning: job.object_matte_warning,
                    gpu_frames: job.gpu_frames,
                    free_memory: None,
                    recent_free_memory: None,
                    cache_budget: job.cache_budget,
                    strict_sink_budget: None,
                    sink_budget: None,
                },
                nested_switches: job.nested_switches,
            };
            match effectcraft_export::export_async(&j, &mut |p| progress(p.done, p.total)).await {
                Ok(r) => Ok(ExportResult {
                    path: r.path,
                    frames: r.frames,
                    width: r.width,
                    height: r.height,
                    bytes: r.bytes,
                    seconds: r.seconds,
                    audio: r.audio,
                    log: r.log,
                    overflow: r.overflow,
                    timing: Some(r.timing),
                }),
                Err(effectcraft_export::ExportError::Cancelled) => Err(effectcraft_engine::render_queue::CANCELLED.into()),
                Err(e) => Err(e.to_string()),
            }
        })
    }
}

/// Rendered RGBA8 frame result.
pub struct RenderedFrame {
    pub width: u32,
    pub height: u32,
    pub rgba: Vec<u8>,
    pub render_ms: f64,
    pub used_gpu: bool,
}

/// Thread-safe iOS engine session wrapper.
pub struct IosSession {
    session: Mutex<Session>,
}

impl IosSession {
    /// Build a fully wired EffectCraft session with optional Apple Metal GPU acceleration.
    pub fn new(use_gpu: bool) -> Self {
        let base_dir = CONFIG_DIR.get().cloned().or_else(|| std::env::var_os("EFFECTCRAFT_CONFIG_DIR").map(PathBuf::from));
        let mut s = Session {
            models_dir: base_dir.as_ref().map(|d| d.join("models")),
            exporter: Some(Arc::new(IosExporter)),
            footage: Arc::new(effectcraft_media::MediaPool::new()),
            importer: Some(Arc::new(IosMediaImporter)),
            expr: Some(Arc::new(effectcraft_expr::Expressions)),
            expr_check: Some(effectcraft_expr::check_syntax),
            plugin_loader: effectcraft_plugin::wasm_available().then_some(effectcraft_plugin::loader as effectcraft_engine::PluginLoader),
            helpers: None,
            plugin_previewer: effectcraft_plugin::wasm_available().then_some(effectcraft_plugin::preview as effectcraft_engine::PluginPreviewer),
            plugins_dir: base_dir.as_ref().map(|d| d.join("Plug-ins")),
            footage_cap: Some(IOS_FOOTAGE_CACHE_CAP),
            ..Default::default()
        };

        effectcraft_script::install(&mut s);

        if use_gpu {
            match effectcraft_gpu::Gpu::try_headless() {
                Ok(gpu) => {
                    s.window_adapter = Some(effectcraft_render::Accelerator::name(&gpu));
                    s.accel = Some(Arc::new(gpu));
                    s.accel_note = None;
                }
                Err(why) => {
                    log::info!("EffectCraft iOS GPU unavailable, falling back to CPU renderer: {why}");
                    s.accel_note = Some(why);
                }
            }
        } else {
            s.accel_note = Some("GPU disabled by caller".into());
        }

        s.apply_cache_budgets();

        Self { session: Mutex::new(s) }
    }

    /// Execute any EffectCraft engine command by ID and JSON params.
    pub fn execute(&self, command_id: &str, params: Value) -> Result<Value, String> {
        let mut s = self.session.lock().unwrap_or_else(|e| e.into_inner());
        s.poll_render();
        s.execute(command_id, params).map_err(|e| e.to_string())
    }

    /// Return a complete, batched snapshot of the studio state for fast SwiftUI updates.
    pub fn snapshot(&self) -> Result<Value, String> {
        let mut s = self.session.lock().unwrap_or_else(|e| e.into_inner());
        s.poll_render();

        let summary = s.execute("project.summary", json!({})).map_err(|e| e.to_string())?;
        let capabilities = s.execute("app.capabilities", json!({})).map_err(|e| e.to_string())?;
        let comp = if s.active_comp_id().is_some() {
            s.execute("comp.info", json!({})).ok()
        } else {
            None
        };

        let selected_layer_tree = if !s.state.selected_layers.is_empty() {
            s.execute("layer.tree", json!({"depth": 12})).ok()
        } else {
            None
        };

        // Enrich snapshot with mask lock/color/rotoBezier metadata and exact layer bounds
        // for precision screen-to-layer coordinate mapping in the iOS Pen/Mask/Roto tools.
        let mut mask_meta = serde_json::Map::new();
        let mut selected_layer_size: Option<[f64; 2]> = None;
        if let Some(cid) = s.active_comp_id()
            && let Some(c) = s.project.comp(cid)
            && let Some(&lid) = s.state.selected_layers.first()
            && let Some(l) = c.layer(lid)
        {
            let (bounds_sz, _) = effectcraft_render::effect_bounds(&s.project, c, l);
            selected_layer_size = Some([bounds_sz[0] as f64, bounds_sz[1] as f64]);
            if let Some(masks) = l.props.sub("masks") {
                for g in masks.groups() {
                    if let effectcraft_project::GroupKind::Mask { locked, color, roto_bezier, .. } = &g.kind {
                        mask_meta.insert(
                            g.uid.to_string(),
                            json!({
                                "locked": locked,
                                "color": color,
                                "rotoBezier": roto_bezier,
                            }),
                        );
                    }
                }
            }
        }

        let roto_status = s.execute("roto.status", json!({})).ok();
        let render_progress = s.execute("renderQueue.progress", json!({})).ok();
        let can_undo = !s.history.undo.is_empty();
        let can_redo = !s.history.redo.is_empty();

        Ok(json!({
            "revision": s.revision,
            "canUndo": can_undo,
            "canRedo": can_redo,
            "summary": summary,
            "comp": comp,
            "selectedLayerTree": selected_layer_tree,
            "maskMeta": mask_meta,
            "selectedLayerSize": selected_layer_size,
            "rotoStatus": roto_status,
            "capabilities": capabilities,
            "renderProgress": render_progress,
        }))
    }

    /// List built-in EffectCraft effects (308+ effects) with categories and parameter specs.
    pub fn list_effects(&self, filter: Option<&str>) -> Result<Value, String> {
        let mut s = self.session.lock().unwrap_or_else(|e| e.into_inner());
        let params = match filter.filter(|f| !f.trim().is_empty()) {
            Some(f) => json!({"filter": f}),
            None => json!({}),
        };
        s.execute("effect.list", params).map_err(|e| e.to_string())
    }

    /// Render a composition frame into RGBA8 pixels using Metal GPU (when active) or CPU fallback.
    pub fn render_frame(&self, comp_id: u64, time_seconds: f64, max_side: u32, transparent: bool) -> Result<RenderedFrame, String> {
        let s = self.session.lock().unwrap_or_else(|e| e.into_inner());
        let cid = if comp_id == 0 {
            s.active_comp_id().ok_or_else(|| "no active composition".to_string())?
        } else {
            ItemId(comp_id)
        };
        let tick = Tick::from_seconds_f64(time_seconds.max(0.0));
        let used_gpu = s.accel.is_some() && s.project.settings.gpu_acceleration;

        let t0 = Instant::now();
        let (width, height, rgba) = s.render_rgba8_alpha(cid, tick, max_side, transparent).map_err(|e| e.to_string())?;
        let render_ms = t0.elapsed().as_secs_f64() * 1000.0;

        Ok(RenderedFrame { width, height, rgba, render_ms, used_gpu })
    }

    /// Render a thumbnail for a project item (composition or footage).
    pub fn render_thumbnail(&self, item_id: u64, time_seconds: f64, max_side: u32) -> Result<RenderedFrame, String> {
        let job = {
            let s = self.session.lock().unwrap_or_else(|e| e.into_inner());
            let tick = Tick::from_seconds_f64(time_seconds.max(0.0));
            s.thumbnail_job(ItemId(item_id), tick, max_side.max(16))
                .ok_or_else(|| format!("item {item_id} has no renderable thumbnail"))?
        };
        let t0 = Instant::now();
        let (width, height, rgba) = job().ok_or_else(|| "thumbnail render cancelled or failed".to_string())?;
        let render_ms = t0.elapsed().as_secs_f64() * 1000.0;
        Ok(RenderedFrame { width, height, rgba, render_ms, used_gpu: false })
    }

    /// Export the active composition to `output_path` in the requested format.
    pub fn export_comp(&self, output_path: &str, format: &str, resolution_div: u32, start_sec: f64, end_sec: f64) -> Result<Value, String> {
        let mut s = self.session.lock().unwrap_or_else(|e| e.into_inner());
        let cid = s.active_comp_id().ok_or_else(|| "no active composition to export".to_string())?;

        if format.eq_ignore_ascii_case("lottie") {
            return s
                .execute("file.exportLottie", json!({"comp": cid.0, "path": output_path}))
                .map_err(|e| e.to_string());
        }

        let resolution = match resolution_div {
            2 => "half",
            3 => "third",
            4 => "quarter",
            _ => "full",
        };

        let mut add_params = json!({
            "comp": cid.0,
            "format": format,
            "output": output_path,
            "resolution": resolution,
        });

        if start_sec >= 0.0 && end_sec > start_sec {
            add_params["timeSpan"] = json!("custom");
            add_params["start"] = json!(start_sec);
            add_params["end"] = json!(end_sec);
        }

        let added = s.execute("renderQueue.add", add_params).map_err(|e| e.to_string())?;
        let rendered = s
            .execute("renderQueue.render", json!({"wait": true, "allowMissing": true}))
            .map_err(|e| e.to_string())?;

        Ok(json!({
            "outputPath": output_path,
            "format": format,
            "queued": added,
            "result": rendered,
        }))
    }

    /// Poll background render progress.
    pub fn poll_render_progress(&self) -> Result<Value, String> {
        let mut s = self.session.lock().unwrap_or_else(|e| e.into_inner());
        s.poll_render();
        s.execute("renderQueue.progress", json!({})).map_err(|e| e.to_string())
    }

    /// Free in-memory layer caches (invoked on iOS memory pressure warnings).
    pub fn purge_caches(&self) {
        let s = self.session.lock().unwrap_or_else(|e| e.into_inner());
        s.layer_cache.clear();
    }

    /// Render clean pre-Roto RGBA8 source pixels of a layer at `frame_index` (for Apple Vision & tracking).
    pub fn render_layer_source(&self, layer_id: u64, frame_index: i64, max_side: u32) -> Result<RenderedFrame, String> {
        let s = self.session.lock().unwrap_or_else(|e| e.into_inner());
        crate::roto_bridge::render_layer_source(&s, layer_id, frame_index, max_side)
    }

    /// Query layer Roto metadata, frame limits, current frame, and per-frame tracking confidence.
    pub fn roto_layer_info(&self, layer_id: u64) -> Result<Value, String> {
        let s = self.session.lock().unwrap_or_else(|e| e.into_inner());
        crate::roto_bridge::layer_roto_info(&s, layer_id)
    }

    /// Inject Apple Vision / tracked per-frame mattes into the layer's native `ec.matte.rotobrush` TrackCache.
    pub fn apply_tracked_mattes(&self, payload: Value) -> Result<Value, String> {
        let mut s = self.session.lock().unwrap_or_else(|e| e.into_inner());
        crate::roto_bridge::apply_tracked_mattes(&mut s, payload)
    }

    /// Run pure-Rust bidirectional temporal object tracking (fallback & validation).
    pub fn auto_track_rust(&self, payload: Value) -> Result<Value, String> {
        let mut s = self.session.lock().unwrap_or_else(|e| e.into_inner());
        crate::roto_bridge::auto_track_rust(&mut s, payload)
    }
}
