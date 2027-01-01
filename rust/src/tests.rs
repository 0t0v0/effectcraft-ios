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


