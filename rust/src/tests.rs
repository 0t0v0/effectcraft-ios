use std::ffi::{CStr, CString};

use serde_json::{Value, json};

use crate::bridge::IosSession;
use crate::{ec_execute, ec_frame_free, ec_get_snapshot, ec_list_effects, ec_render_frame, ec_session_free, ec_session_new, ec_string_free};

#[test]
fn demo_project_renders_and_lists_300_plus_effects() {
    let session = IosSession::new(false);

    let demo = session.execute("file.openDemoProject", json!({})).expect("open demo project");
    assert!(!demo.is_null());

    let snap = session.snapshot().expect("snapshot after demo open");
    assert!(snap["comp"]["width"].as_u64().unwrap_or(0) > 0);
    assert!(!snap["comp"]["layers"].as_array().unwrap().is_empty());

    let effects = session.list_effects(None).expect("list all effects");
    let count = effects.as_array().map(Vec::len).unwrap_or(0);
    assert!(count >= 300, "expected 300+ built-in EffectCraft effects, got {count}");

    let frame = session.render_frame(0, 0.5, 480, false).expect("render demo frame");
    assert!(frame.width > 0 && frame.height > 0);
    assert_eq!(frame.rgba.len(), (frame.width * frame.height * 4) as usize);
    assert!(frame.rgba.iter().any(|&b| b != 0), "rendered demo frame should not be all zeros");
}

#[test]
fn create_comp_layers_effects_keyframes_and_export_mp4() {
    let session = IosSession::new(false);

    session
        .execute(
            "comp.new",
            json!({
                "name": "iPhone Reel",
                "width": 360,
                "height": 640,
                "frameRate": 24,
                "duration": 0.5,
                "background": "#10121a"
            }),
        )
        .expect("create vertical comp");

    session
        .execute("layer.newSolid", json!({"name": "Backdrop", "color": "#1e1b4b"}))
        .expect("add solid layer");

    session
        .execute("layer.newText", json!({"text": "EffectCraft iOS", "size": 42, "fill": "#ffffff"}))
        .expect("add text layer");

    session
        .execute("effect.apply", json!({"effect": "Gaussian Blur"}))
        .expect("apply Gaussian Blur");

    // Animate opacity from 0% to 100% with keyframes
    session.execute("time.set", json!({"time": 0.0})).expect("seek 0s");
    session
        .execute("prop.toggleAnimation", json!({"path": "transform/opacity"}))
        .expect("enable opacity keyframes");
    session
        .execute("prop.set", json!({"path": "transform/opacity", "value": 0.0}))
        .expect("set opacity 0%");

    session.execute("time.set", json!({"time": 0.25})).expect("seek 0.25s");
    session
        .execute("prop.set", json!({"path": "transform/opacity", "value": 100.0}))
        .expect("set opacity 100%");

    let frame = session.render_frame(0, 0.25, 360, false).expect("render composed frame");
    assert_eq!(frame.width, 203.min(360).max(frame.width)); // aspect ratio preserved
    assert!(frame.height <= 360);
    assert_eq!(frame.rgba.len(), (frame.width * frame.height * 4) as usize);

    // Export real H.264 MP4 using EffectCraft's pure-Rust encoder
    let tmp = tempfile::tempdir().expect("tempdir");
    let mp4_path = tmp.path().join("iphone_reel.mp4");
    let export_res = session
        .export_comp(mp4_path.to_str().unwrap(), "h264", 2, 0.0, 0.25)
        .expect("export h264 mp4");
    assert_eq!(export_res["format"], "h264");
    let meta = std::fs::metadata(&mp4_path).expect("exported mp4 exists");
    assert!(meta.len() > 512, "exported mp4 should be non-empty, got {} bytes", meta.len());

    // Export Lottie JSON too
    let lottie_path = tmp.path().join("iphone_reel.json");
    session
        .export_comp(lottie_path.to_str().unwrap(), "lottie", 1, -1.0, -1.0)
        .expect("export lottie json");
    let lottie_bytes = std::fs::read(&lottie_path).expect("lottie file readable");
    let lottie_json: Value = serde_json::from_slice(&lottie_bytes).expect("valid lottie json");
    assert!(lottie_json.get("layers").is_some());
}

#[test]
fn c_ffi_roundtrip_is_memory_and_panic_safe() {
    unsafe {
        let handle = ec_session_new(false);
        assert!(!handle.is_null());

        let cmd = CString::new("file.openDemoProject").unwrap();
        let params = CString::new("{}").unwrap();
        let res_ptr = ec_execute(handle, cmd.as_ptr(), params.as_ptr());
        assert!(!res_ptr.is_null());
        let res: Value = serde_json::from_str(CStr::from_ptr(res_ptr).to_str().unwrap()).unwrap();
        assert_eq!(res["ok"], true);
        ec_string_free(res_ptr);

        let snap_ptr = ec_get_snapshot(handle);
        let snap: Value = serde_json::from_str(CStr::from_ptr(snap_ptr).to_str().unwrap()).unwrap();
        assert_eq!(snap["ok"], true);
        ec_string_free(snap_ptr);

        let filter = CString::new("Blur").unwrap();
        let fx_ptr = ec_list_effects(handle, filter.as_ptr());
        let fx: Value = serde_json::from_str(CStr::from_ptr(fx_ptr).to_str().unwrap()).unwrap();
        assert_eq!(fx["ok"], true);
        assert!(!fx["data"].as_array().unwrap().is_empty());
        ec_string_free(fx_ptr);

        let frame = ec_render_frame(handle, 0, 0.0, 240, false);
        assert!(frame.error.is_null());
        assert!(frame.width > 0 && frame.height > 0 && !frame.data.is_null());
        ec_frame_free(frame);

        ec_session_free(handle);
    }
}

#[test]
fn swift_json_schema_contract_all_demo_layers_and_effects() {
    let session = IosSession::new(false);
    session.execute("file.openDemoProject", json!({})).expect("demo");

    let snap = session.snapshot().expect("initial snap");
    println!("INITIAL SNAPSHOT KEYS: {:?}", snap.as_object().unwrap().keys().collect::<Vec<_>>());
    println!("RENDER PROGRESS: {}", snap["renderProgress"]);
    println!("SUMMARY SAMPLE: {}", snap["summary"]);
    println!("CAPABILITIES SAMPLE: {}", snap["capabilities"]);

    let layers = snap["comp"]["layers"].as_array().unwrap().clone();
    for layer in &layers {
        let id = layer["id"].as_u64().unwrap();
        session.execute("layer.select", json!({"layers": [id]})).expect("select layer");
        let s = session.snapshot().expect("layer snap");
        let tree = &s["selectedLayerTree"];
        assert!(tree.is_object(), "layer {id} should produce selectedLayerTree object");
        // Walk every node in properties and verify uid/path/name/options shape
        fn walk(node: &Value) {
            assert!(node["path"].is_string(), "path not string: {node}");
            assert!(node["uid"].is_u64(), "uid not u64: {node}");
            assert!(node["name"].is_string(), "name not string: {node}");
            if let Some(opts) = node.get("options") {
                for o in opts.as_array().expect("options should be array") {
                    assert!(o.is_object(), "option item: {o}");
                    assert!(o["value"].is_u64() || o["value"].is_i64(), "option value: {o}");
                    assert!(o["label"].is_string(), "option label: {o}");
                }
            }
            if let Some(children) = node.get("children").and_then(Value::as_array) {
                for c in children {
                    walk(c);
                }
            }
        }
        walk(&tree["properties"]);
    }

    let fx = session.list_effects(None).expect("list effects");
    let arr = fx.as_array().expect("effects array");
    println!("EFFECT SAMPLE 0: {}", arr[0]);
    for e in arr {
        assert!(e["id"].is_string());
        assert!(e["name"].is_string());
        assert!(e["category"].is_string());
        assert!(e["gpu"].is_boolean());
        for p in e["params"].as_array().unwrap() {
            assert!(p["id"].is_string(), "param id: {p}");
            assert!(p["name"].is_string(), "param name: {p}");
            assert!(p["type"].is_string(), "param type: {p}");
            if let Some(opts) = p.get("options") {
                for o in opts.as_array().expect("param options array") {
                    assert!(o["label"].is_string(), "param option: {o}");
                }
            }
        }
    }
    println!("VALIDATED {} DEMO LAYERS AND {} EFFECTS", layers.len(), arr.len());
}

#[test]
fn phase2_all_31_priority_effects_exist_and_render() {
    let session = IosSession::new(false);
    session
        .execute(
            "comp.new",
            json!({
                "name": "Effects Audit",
                "width": 160,
                "height": 90,
                "frameRate": 30,
                "duration": 2.0,
                "background": "#101828"
            }),
        )
        .expect("create comp");

    let catalog = session.list_effects(None).expect("list effects");
    let catalog_ids: std::collections::HashSet<String> = catalog
        .as_array()
        .unwrap()
        .iter()
        .filter_map(|e| e["id"].as_str().map(String::from))
        .collect();

    let priority_31 = [
        // Color
        "ec.color.exposure",
        "ec.color.brightnesscontrast",
        "ec.color.levels",
        "ec.color.curves",
        "ec.color.huesaturation",
        "ec.color.colorbalance",
        "ec.color.lumetri",
        "ec.color.vibrance",
        "ec.utility.applylut",
        // Blur & Sharpen
        "ec.blur.gaussian",
        "ec.blur.directional",
        "ec.blur.radial",
        "ec.time.ccforcemotionblur",
        "ec.blur.sharpen",
        // Glow & Lighting
        "ec.stylize.glow",
        "ec.vr.glow",
        "ec.stylize.ccvignette",
        "ec.generate.cclightrays",
        "ec.generate.lensflare",
        // Distortion & Transform
        "ec.distort.displacementmap",
        "ec.distort.wavewarp",
        "ec.distort.turbulentdisplace",
        "ec.distort.ripple",
        "ec.distort.cclens",
        "ec.distort.transform",
        // Stylize & Noise
        "ec.stylize.posterize",
        "ec.stylize.mosaic",
        "ec.stylize.findedges",
        "ec.noise.noise",
        "ec.noise.addgrain",
        "ec.vr.chromaticaberrations",
    ];

    session
        .execute("layer.newSolid", json!({"name": "Subject", "color": "#3b82f6", "width": 120, "height": 60}))
        .expect("create solid");

    for fx_id in priority_31 {
        assert!(catalog_ids.contains(fx_id), "Priority effect missing from engine catalog: {fx_id}");
        session
            .execute("effect.apply", json!({"effect": fx_id}))
            .unwrap_or_else(|e| panic!("Failed to apply {fx_id}: {e}"));
        let frame = session.render_frame(0, 0.2, 160, false).unwrap_or_else(|e| panic!("Failed to render {fx_id}: {e}"));
        assert_eq!(frame.width, 160);
        assert_eq!(frame.height, 90);
        assert_eq!(frame.rgba.len(), (160 * 90 * 4) as usize);
        session.execute("effect.removeAll", json!({})).expect("clear effects between checks");
    }
}

#[test]
fn phase2_effect_chaining_stack_ops_animated_params_and_project_persistence() {
    let session = IosSession::new(false);
    session
        .execute(
            "comp.new",
            json!({
                "name": "FX Chain Test",
                "width": 192,
                "height": 108,
                "frameRate": 30,
                "duration": 2.0,
                "background": "#0a0c12"
            }),
        )
        .expect("comp");

    let layer_a = session
        .execute("layer.newSolid", json!({"name": "Layer A", "color": "#ef4444", "width": 100, "height": 60}))
        .expect("layer A")["layer"]
        .as_u64()
        .unwrap();
    let layer_b = session
        .execute("layer.newSolid", json!({"name": "Layer B", "color": "#22c55e", "width": 60, "height": 40}))
        .expect("layer B")["layer"]
        .as_u64()
        .unwrap();

    // Select Layer A and chain 3 real effects
    session.execute("layer.select", json!({"layers": [layer_a]})).expect("select A");
    session.execute("effect.apply", json!({"effect": "ec.color.exposure"})).expect("apply exposure");
    session.execute("effect.apply", json!({"effect": "ec.blur.gaussian"})).expect("apply blur");
    session.execute("effect.apply", json!({"effect": "ec.stylize.glow"})).expect("apply glow");

    let snap = session.snapshot().expect("snap");
    let fx_children = snap["selectedLayerTree"]["properties"]["children"]
        .as_array()
        .unwrap()
        .iter()
        .find(|c| c["path"].as_str().map(|s| s.eq_ignore_ascii_case("effects")).unwrap_or(false))
        .expect("effects group")["children"]
        .as_array()
        .unwrap()
        .clone();
    assert_eq!(fx_children.len(), 3, "expected 3 chained effects on Layer A");

    let exposure_uid = fx_children[0]["uid"].as_u64().unwrap();
    let blur_uid = fx_children[1]["uid"].as_u64().unwrap();
    let glow_uid = fx_children[2]["uid"].as_u64().unwrap();

    // Reorder Glow to index 1 (first in chain)
    session
        .execute("effect.reorder", json!({"layer": layer_a, "effect": glow_uid, "index": 1}))
        .expect("reorder glow");

    // Bypass Exposure
    session
        .execute("effect.toggle", json!({"layer": layer_a, "effect": exposure_uid, "value": false}))
        .expect("bypass exposure");

    // Duplicate Glow
    session
        .execute("effect.duplicate", json!({"layer": layer_a, "effect": glow_uid}))
        .expect("duplicate glow");

    // Copy Blur and Paste onto Layer B
    session
        .execute("effect.copy", json!({"layer": layer_a, "effect": blur_uid}))
        .expect("copy blur");
    session
        .execute("effect.paste", json!({"layers": [layer_b]}))
        .expect("paste blur to Layer B");

    // Animate Gaussian Blur blurriness with keyframes at t=0.0 (0px) and t=0.5 (40px)
    let snap_after = session.snapshot().expect("snap after ops");
    let blur_node = snap_after["selectedLayerTree"]["properties"]["children"]
        .as_array()
        .unwrap()
        .iter()
        .find(|c| c["path"].as_str().map(|s| s.eq_ignore_ascii_case("effects")).unwrap_or(false))
        .unwrap()["children"]
        .as_array()
        .unwrap()
        .iter()
        .find(|c| c["uid"].as_u64() == Some(blur_uid))
        .expect("find blur node");
    let blurriness_path = blur_node["children"]
        .as_array()
        .unwrap()
        .iter()
        .find(|p| p["match"].as_str() == Some("blurriness") || p["name"].as_str() == Some("Blurriness"))
        .expect("find blurriness param")["path"]
        .as_str()
        .unwrap()
        .to_string();

    session
        .execute(
            "prop.addKey",
            json!({"layer": layer_a, "path": blurriness_path, "time": 0.0, "timeBase": "comp", "value": 0.0}),
        )
        .expect("add blur key 0s");
    session
        .execute(
            "prop.addKey",
            json!({"layer": layer_a, "path": blurriness_path, "time": 0.5, "timeBase": "comp", "value": 40.0}),
        )
        .expect("add blur key 0.5s");

    let f0 = session.render_frame(0, 0.0, 192, false).expect("render t=0");
    let f1 = session.render_frame(0, 0.5, 192, false).expect("render t=0.5");
    assert_ne!(f0.rgba, f1.rgba, "animated Gaussian Blur keyframes must visually change rendered frame");

    // Save project to disk and reopen in a brand-new session to verify full persistence
    let tmp = tempfile::tempdir().expect("tempdir");
    let proj_path = tmp.path().join("phase2_fx_test.ecproj");
    session
        .execute("file.saveAs", json!({"path": proj_path.to_str().unwrap()}))
        .expect("save project");

    let reopened = IosSession::new(false);
    reopened
        .execute("file.open", json!({"path": proj_path.to_str().unwrap()}))
        .expect("reopen saved project");
    reopened.execute("layer.select", json!({"layers": [layer_a]})).expect("select A after reopen");

    let reopened_snap = reopened.snapshot().expect("reopened snap");
    let reopened_fx = reopened_snap["selectedLayerTree"]["properties"]["children"]
        .as_array()
        .unwrap()
        .iter()
        .find(|c| c["path"].as_str().map(|s| s.eq_ignore_ascii_case("effects")).unwrap_or(false))
        .expect("reopened effects group")["children"]
        .as_array()
        .unwrap();

    assert_eq!(reopened_fx.len(), 4, "reopened Layer A should preserve all 4 effects (Exposure + Blur + 2x Glow)");
    let reopened_blur = reopened_fx
        .iter()
        .find(|e| e["effect"].as_str() == Some("ec.blur.gaussian"))
        .expect("reopened Gaussian Blur");
    let reopened_blur_param = reopened_blur["children"]
        .as_array()
        .unwrap()
        .iter()
        .find(|p| p["match"].as_str() == Some("blurriness"))
        .expect("reopened blurriness param");
    assert_eq!(
        reopened_blur_param["keys"].as_array().map(Vec::len),
        Some(2),
        "reopened project must preserve effect parameter keyframes"
    );

    let reopened_exp = reopened_fx
        .iter()
        .find(|e| e["effect"].as_str() == Some("ec.color.exposure"))
        .expect("reopened Exposure");
    assert_eq!(reopened_exp["enabled"].as_bool(), Some(false), "reopened project must preserve bypassed effect state");
}

fn find_masks_children(snap: &Value) -> Vec<Value> {
    snap["selectedLayerTree"]["properties"]["children"]
        .as_array()
        .and_then(|arr| {
            arr.iter()
                .find(|c| c["path"].as_str().map(|s| s.eq_ignore_ascii_case("masks")).unwrap_or(false))
        })
        .and_then(|g| g["children"].as_array())
        .cloned()
        .unwrap_or_default()
}

fn rgba_pixel(frame: &crate::bridge::RenderedFrame, x: u32, y: u32) -> [u8; 4] {
    let idx = ((y * frame.width + x) * 4) as usize;
    [frame.rgba[idx], frame.rgba[idx + 1], frame.rgba[idx + 2], frame.rgba[idx + 3]]
}

#[test]
fn phase3_masks_bezier_operations_alpha_compositing_and_export() {
    let session = IosSession::new(false);
    session
        .execute(
            "comp.new",
            json!({
                "name": "Phase3 Mask Ops",
                "width": 200,
                "height": 200,
                "frameRate": 30,
                "duration": 1.0,
                "background": "#000000"
            }),
        )
        .expect("create comp");

    // Full-frame bright red solid so masked vs unmasked pixels are crystal clear
    let layer_id = session
        .execute("layer.newSolid", json!({"name": "RedPlate", "color": "#ff0000", "width": 200, "height": 200}))
        .expect("create solid")["layer"]
        .as_u64()
        .unwrap();
    session.execute("layer.select", json!({"layers": [layer_id]})).expect("select layer");

    // 1. Create a custom Bezier mask via mask.new + addVertex + insertVertex + setVertex + convertVertex + setClosed
    session
        .execute(
            "mask.new",
            json!({
                "layer": layer_id,
                "vertices": [[40.0, 40.0], [160.0, 40.0], [160.0, 160.0]],
                "closed": false,
                "mode": "Add"
            }),
        )
        .expect("mask.new");

    let masks_1 = find_masks_children(&session.snapshot().expect("snap 1"));
    assert_eq!(masks_1.len(), 1, "expected 1 created custom mask");
    let m1_uid = masks_1[0]["uid"].as_u64().unwrap();

    // Add 4th corner vertex to form square [40..160] x [40..160], then close path
    session
        .execute(
            "mask.addVertex",
            json!({"layer": layer_id, "mask": m1_uid, "point": [40.0, 160.0], "in": [0.0, 0.0], "out": [0.0, 0.0]}),
        )
        .expect("mask.addVertex");
    session
        .execute("mask.setClosed", json!({"layer": layer_id, "mask": m1_uid, "closed": true}))
        .expect("mask.setClosed");

    // Insert vertex on segment 0, convert to smooth & tweak Bezier tangents, then delete the extra vertex
    session
        .execute("mask.insertVertex", json!({"layer": layer_id, "mask": m1_uid, "segment": 0, "t": 0.5}))
        .expect("mask.insertVertex");
    session
        .execute("mask.convertVertex", json!({"layer": layer_id, "mask": m1_uid, "index": 1, "smooth": true}))
        .expect("mask.convertVertex smooth");
    session
        .execute(
            "mask.setVertex",
            json!({"layer": layer_id, "mask": m1_uid, "index": 1, "in": [-12.0, 0.0], "out": [12.0, 0.0]}),
        )
        .expect("mask.setVertex tangents");
    session
        .execute("mask.deleteVertices", json!({"vertices": [{"layer": layer_id, "mask": m1_uid, "index": 1}]}))
        .expect("mask.deleteVertices");

    // Verify rendered alpha compositing: center (100,100) is bright red, corner (10,10) is transparent/black
    let f_add = session.render_frame(0, 0.0, 200, true).expect("render Add mask");
    let center_add = rgba_pixel(&f_add, 100, 100);
    let corner_add = rgba_pixel(&f_add, 10, 10);
    assert!(center_add[0] > 200 && center_add[3] > 200, "inside Add mask should be opaque red, got {center_add:?}");
    assert!(corner_add[3] < 20, "outside Add mask should be transparent, got {corner_add:?}");

    // 2. Test Inversion: flips inside vs outside!
    session
        .execute("layer.mask.invert", json!({"layer": layer_id, "mask": m1_uid, "value": true}))
        .expect("invert mask");
    let f_inv = session.render_frame(0, 0.0, 200, true).expect("render inverted mask");
    let center_inv = rgba_pixel(&f_inv, 100, 100);
    let corner_inv = rgba_pixel(&f_inv, 10, 10);
    assert!(center_inv[3] < 20, "inside inverted mask should be transparent, got {center_inv:?}");
    assert!(corner_inv[0] > 200 && corner_inv[3] > 200, "outside inverted mask should be opaque red, got {corner_inv:?}");
    // Restore non-inverted
    session
        .execute("layer.mask.invert", json!({"layer": layer_id, "mask": m1_uid, "value": false}))
        .expect("un-invert mask");

    // 3. Test Feather & Expansion
    let m1_path_base = masks_1[0]["path"].as_str().unwrap().to_string();
    session
        .execute("prop.set", json!({"layer": layer_id, "path": format!("{m1_path_base}/feather"), "value": [30.0, 30.0]}))
        .expect("set feather");
    let f_feathered = session.render_frame(0, 0.0, 200, true).expect("render feathered");
    // Pixel right on the edge (40, 100) should now have partial/soft alpha rather than hard 0 or 255
    let edge_feathered = rgba_pixel(&f_feathered, 40, 100);
    assert!(edge_feathered[3] > 30 && edge_feathered[3] < 230, "feathered mask edge should have smooth partial alpha, got {edge_feathered:?}");

    // Reset feather to 0 and test positive Expansion (+25px expands [40..160] out to [15..185])
    session
        .execute("prop.set", json!({"layer": layer_id, "path": format!("{m1_path_base}/feather"), "value": [0.0, 0.0]}))
        .expect("reset feather");
    session
        .execute("prop.set", json!({"layer": layer_id, "path": format!("{m1_path_base}/expansion"), "value": 25.0}))
        .expect("set expansion +25");
    let f_expanded = session.render_frame(0, 0.0, 200, true).expect("render expanded");
    let expanded_pt = rgba_pixel(&f_expanded, 25, 100);
    assert!(expanded_pt[3] > 200, "expanded mask should cover (25,100), got {expanded_pt:?}");
    session
        .execute("prop.set", json!({"layer": layer_id, "path": format!("{m1_path_base}/expansion"), "value": 0.0}))
        .expect("reset expansion");

    // 4. Multiple masks on same layer + Mask operations (Subtract, Intersect, Difference, None)
    session
        .execute("layer.addMask", json!({"layer": layer_id, "shape": "ellipse", "rect": [75.0, 75.0, 50.0, 50.0], "mode": "Subtract"}))
        .expect("add second mask Subtract");
    let masks_2 = find_masks_children(&session.snapshot().expect("snap 2"));
    assert_eq!(masks_2.len(), 2, "expected 2 masks on layer");
    let m2_uid = masks_2[1]["uid"].as_u64().unwrap();

    // Subtract punches a hole at the center (100,100) while keeping (55,100) opaque!
    let f_sub = session.render_frame(0, 0.0, 200, true).expect("render Add+Subtract");
    assert!(rgba_pixel(&f_sub, 100, 100)[3] < 20, "Subtract mask should punch hole at center");
    assert!(rgba_pixel(&f_sub, 55, 100)[3] > 200, "Region outside Subtract hole should stay opaque");

    // Intersect keeps ONLY the overlapping center (100,100), clearing (55,100)
    session
        .execute("layer.mask.mode", json!({"layer": layer_id, "mask": m2_uid, "mode": "Intersect"}))
        .expect("mode Intersect");
    let f_int = session.render_frame(0, 0.0, 200, true).expect("render Add+Intersect");
    assert!(rgba_pixel(&f_int, 100, 100)[3] > 200, "Intersect should keep center");
    assert!(rgba_pixel(&f_int, 55, 100)[3] < 20, "Intersect should clear non-overlapping region");

    // Difference clears overlap (100,100) and keeps non-overlap (55,100)
    session
        .execute("layer.mask.mode", json!({"layer": layer_id, "mask": m2_uid, "mode": "Difference"}))
        .expect("mode Difference");
    let f_diff = session.render_frame(0, 0.0, 200, true).expect("render Add+Difference");
    assert!(rgba_pixel(&f_diff, 100, 100)[3] < 20, "Difference should cancel center overlap");
    assert!(rgba_pixel(&f_diff, 55, 100)[3] > 200, "Difference should preserve outer ring");

    // Mode None disables second mask's contribution (center becomes opaque again)
    session
        .execute("layer.mask.mode", json!({"layer": layer_id, "mask": m2_uid, "mode": "None"}))
        .expect("mode None");
    let f_none = session.render_frame(0, 0.0, 200, true).expect("render mode None");
    assert!(rgba_pixel(&f_none, 100, 100)[3] > 200, "Mode None should leave center opaque");

    // 5. Lock, visibility toggle, rename, duplicate, delete
    session.execute("layer.mask.lock", json!({"layer": layer_id, "mask": m2_uid, "value": true})).expect("lock m2");
    session.execute("prop.setGroupEnabled", json!({"layer": layer_id, "prop": m2_uid, "value": false})).expect("hide m2");
    session.execute("prop.renameGroup", json!({"layer": layer_id, "prop": m2_uid, "name": "Inner Cutout"})).expect("rename m2");
    let snap_meta = session.snapshot().expect("snap meta");
    assert_eq!(snap_meta["maskMeta"][m2_uid.to_string()]["locked"].as_bool(), Some(true), "maskMeta should expose locked=true");
    let masks_meta = find_masks_children(&snap_meta);
    assert_eq!(masks_meta[1]["name"].as_str(), Some("Inner Cutout"));
    assert_eq!(masks_meta[1]["enabled"].as_bool(), Some(false));

    session.execute("prop.duplicateGroup", json!({"layer": layer_id, "prop": m2_uid})).expect("duplicate m2");
    assert_eq!(find_masks_children(&session.snapshot().expect("snap dup")).len(), 3);
    session.execute("mask.remove", json!({"layer": layer_id, "mask": m2_uid})).expect("remove m2");
    assert_eq!(find_masks_children(&session.snapshot().expect("snap del")).len(), 2);

    // 6. Export masked composition to MP4 and verify non-empty valid video file
    let tmp = tempfile::tempdir().expect("tempdir");
    let mp4_path = tmp.path().join("masked_export.mp4");
    let export_res = session
        .export_comp(mp4_path.to_str().unwrap(), "h264", 1, 0.0, 0.25)
        .expect("export masked h264");
    assert_eq!(export_res["format"], "h264");
    assert!(std::fs::metadata(&mp4_path).unwrap().len() > 512, "exported masked mp4 must be non-empty");
}

#[test]
fn phase3_animated_mask_path_and_properties_persist_across_reload() {
    let session = IosSession::new(false);
    session
        .execute(
            "comp.new",
            json!({
                "name": "Phase3 Animated Masks",
                "width": 160,
                "height": 160,
                "frameRate": 30,
                "duration": 1.0,
                "background": "#000000"
            }),
        )
        .expect("comp");

    let layer_id = session
        .execute("layer.newSolid", json!({"name": "MaskAnim", "color": "#00ff88", "width": 160, "height": 160}))
        .expect("solid")["layer"]
        .as_u64()
        .unwrap();
    session.execute("layer.select", json!({"layers": [layer_id]})).expect("select");
    session
        .execute("layer.addMask", json!({"layer": layer_id, "shape": "rect", "rect": [10.0, 10.0, 50.0, 50.0], "mode": "Add"}))
        .expect("add rect mask");

    let masks = find_masks_children(&session.snapshot().expect("snap"));
    let mask_uid = masks[0]["uid"].as_u64().unwrap();
    let mask_path_prefix = masks[0]["path"].as_str().unwrap().to_string();

    // Animate Mask Path (shift vertex 2 from (60,60) at t=0 to (140,140) at t=0.5), Opacity, Feather, Expansion
    session.execute("time.set", json!({"time": 0.0})).expect("t=0");
    session.execute("prop.toggleAnimation", json!({"layer": layer_id, "path": format!("{mask_path_prefix}/path")})).expect("anim path");
    session.execute("prop.addKey", json!({"layer": layer_id, "path": format!("{mask_path_prefix}/opacity"), "time": 0.0, "timeBase": "comp", "value": 30.0})).expect("op k0");
    session.execute("prop.addKey", json!({"layer": layer_id, "path": format!("{mask_path_prefix}/feather"), "time": 0.0, "timeBase": "comp", "value": [0.0, 0.0]})).expect("fe k0");
    session.execute("prop.addKey", json!({"layer": layer_id, "path": format!("{mask_path_prefix}/expansion"), "time": 0.0, "timeBase": "comp", "value": 0.0})).expect("ex k0");

    session.execute("time.set", json!({"time": 0.5})).expect("t=0.5");
    session
        .execute("mask.setVertex", json!({"layer": layer_id, "mask": mask_uid, "index": 2, "point": [140.0, 140.0]}))
        .expect("animate mask vertex at t=0.5");
    session.execute("prop.addKey", json!({"layer": layer_id, "path": format!("{mask_path_prefix}/opacity"), "time": 0.5, "timeBase": "comp", "value": 100.0})).expect("op k1");
    session.execute("prop.addKey", json!({"layer": layer_id, "path": format!("{mask_path_prefix}/feather"), "time": 0.5, "timeBase": "comp", "value": [16.0, 16.0]})).expect("fe k1");
    session.execute("prop.addKey", json!({"layer": layer_id, "path": format!("{mask_path_prefix}/expansion"), "time": 0.5, "timeBase": "comp", "value": 12.0})).expect("ex k1");

    let frame_t0 = session.render_frame(0, 0.0, 160, true).expect("render t=0");
    let frame_t5 = session.render_frame(0, 0.5, 160, true).expect("render t=0.5");
    assert_ne!(frame_t0.rgba, frame_t5.rgba, "animated mask path & properties must visually change frames across time");

    // Save to .ecproj and reopen in a completely fresh session
    let tmp = tempfile::tempdir().expect("tempdir");
    let proj_path = tmp.path().join("phase3_masks.ecproj");
    session.execute("file.saveAs", json!({"path": proj_path.to_str().unwrap()})).expect("saveAs");

    let reopened = IosSession::new(false);
    reopened.execute("file.open", json!({"path": proj_path.to_str().unwrap()})).expect("open saved");
    reopened.execute("layer.select", json!({"layers": [layer_id]})).expect("select after reopen");
    let reopened_masks = find_masks_children(&reopened.snapshot().expect("reopened snap"));
    assert_eq!(reopened_masks.len(), 1, "reopened project must retain mask");

    let children = reopened_masks[0]["children"].as_array().unwrap();
    for prop_id in ["path", "opacity", "feather", "expansion"] {
        let node = children
            .iter()
            .find(|c| c["match"].as_str() == Some(prop_id))
            .unwrap_or_else(|| panic!("missing mask child property {prop_id}"));
        assert_eq!(
            node["keys"].as_array().map(Vec::len),
            Some(2),
            "reopened project must preserve 2 keyframes on mask {prop_id}"
        );
    }

    let reopened_t5 = reopened.render_frame(0, 0.5, 160, true).expect("render reopened t=0.5");
    assert_eq!(reopened_t5.rgba, frame_t5.rgba, "reopened project must render identical masked pixels");
}

#[test]
fn phase3_roto_brush_strokes_propagation_freeze_and_render() {
    let session = IosSession::new(false);
    session
        .execute(
            "comp.new",
            json!({
                "name": "Phase3 Roto Brush",
                "width": 160,
                "height": 120,
                "frameRate": 24,
                "duration": 0.5,
                "background": "#000000"
            }),
        )
        .expect("comp");

    let layer_id = session
        .execute("layer.newSolid", json!({"name": "SubjectPlate", "color": "#38bdf8", "width": 160, "height": 120}))
        .expect("solid")["layer"]
        .as_u64()
        .unwrap();
    session.execute("layer.select", json!({"layers": [layer_id]})).expect("select");

    // Configure Roto Brush options
    session
        .execute("roto.options", json!({"diameter": 24.0, "refineDiameter": 14.0, "view": "alphaBoundary"}))
        .expect("roto.options");

    // Paint foreground (+), background (-), and refine edge strokes
    session
        .execute(
            "roto.stroke",
            json!({"layer": layer_id, "kind": "fg", "points": [[70.0, 50.0], [90.0, 60.0], [80.0, 75.0]], "radius": 14.0}),
        )
        .expect("roto fg stroke");
    session
        .execute(
            "roto.stroke",
            json!({"layer": layer_id, "kind": "bg", "points": [[10.0, 10.0], [150.0, 10.0]], "radius": 12.0}),
        )
        .expect("roto bg stroke");
    session
        .execute(
            "roto.stroke",
            json!({"layer": layer_id, "kind": "refine", "points": [[65.0, 55.0], [95.0, 55.0]], "radius": 8.0}),
        )
        .expect("roto refine stroke");

    // Propagate across nearby frames synchronously
    session
        .execute("roto.propagate", json!({"layer": layer_id, "direction": "both", "wait": true}))
        .expect("roto.propagate");

    // Render frame with Roto Brush matte active
    let frame = session.render_frame(0, 0.0, 160, true).expect("render roto frame");
    assert_eq!(frame.rgba.len(), (160 * 120 * 4) as usize);
    assert!(frame.rgba.iter().any(|&b| b > 0), "roto brushed frame must contain visible foreground pixels");

    // Freeze, verify status in snapshot, unfreeze, and clear strokes
    session.execute("roto.freeze", json!({"layer": layer_id, "wait": true})).expect("roto.freeze");
    let snap = session.snapshot().expect("snap with rotoStatus");
    assert!(snap["rotoStatus"].is_object(), "snapshot must expose rotoStatus");
    session.execute("roto.unfreeze", json!({"layer": layer_id})).expect("roto.unfreeze");
    session.execute("roto.clearStrokes", json!({"layer": layer_id, "frame": 0})).expect("roto.clearStrokes frame 0");
    session.execute("roto.clearStrokes", json!({"layer": layer_id})).expect("roto.clearStrokes all");
}



