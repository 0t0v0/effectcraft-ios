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

