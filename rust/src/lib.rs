//! Panic-safe C-FFI entrypoints for the EffectCraft iOS SwiftUI app.
//!
//! All functions match `include/effectcraft_ios.h` and catch Rust panics across the FFI boundary.

mod bridge;
mod roto_bridge;

#[cfg(test)]
mod tests;

use std::ffi::{CStr, CString, c_char};
use std::panic::{AssertUnwindSafe, catch_unwind};
use std::ptr;

use bridge::{IosSession, RenderedFrame};
use serde_json::{Value, json};

/// Opaque session pointer exposed to C / Swift.
pub struct EffectCraftSessionHandle {
    inner: IosSession,
}

/// C-compatible rendered RGBA8 frame buffer.
#[repr(C)]
pub struct ECFrameBuffer {
    pub width: u32,
    pub height: u32,
    pub data: *mut u8,
    pub len: usize,
    pub render_ms: f64,
    pub used_gpu: bool,
    pub error: *mut c_char,
}

impl ECFrameBuffer {
    fn from_frame(mut frame: RenderedFrame) -> Self {
        frame.rgba.shrink_to_fit();
        let len = frame.rgba.len();
        let data = if len == 0 {
            ptr::null_mut()
        } else {
            let ptr = frame.rgba.as_mut_ptr();
            std::mem::forget(frame.rgba);
            ptr
        };
        Self {
            width: frame.width,
            height: frame.height,
            data,
            len,
            render_ms: frame.render_ms,
            used_gpu: frame.used_gpu,
            error: ptr::null_mut(),
        }
    }

    fn from_error(msg: impl Into<String>) -> Self {
        Self {
            width: 0,
            height: 0,
            data: ptr::null_mut(),
            len: 0,
            render_ms: 0.0,
            used_gpu: false,
            error: into_c_string(msg.into()),
        }
    }
}

fn into_c_string(s: String) -> *mut c_char {
    let clean = s.replace('\0', " ");
    match CString::new(clean) {
        Ok(c) => c.into_raw(),
        Err(_) => ptr::null_mut(),
    }
}

fn ok_envelope(data: Value) -> *mut c_char {
    into_c_string(json!({"ok": true, "data": data}).to_string())
}

fn err_envelope(msg: impl Into<String>) -> *mut c_char {
    into_c_string(json!({"ok": false, "error": msg.into()}).to_string())
}

unsafe fn opt_str<'a>(ptr: *const c_char) -> Option<&'a str> {
    if ptr.is_null() {
        return None;
    }
    unsafe { CStr::from_ptr(ptr) }.to_str().ok()
}

/// Configure iOS sandbox config & fonts directories before creating a session.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ec_init_environment(config_dir: *const c_char, fonts_dir: *const c_char) {
    let _ = catch_unwind(|| {
        let cfg = unsafe { opt_str(config_dir) };
        let fonts = unsafe { opt_str(fonts_dir) };
        bridge::init_environment(cfg, fonts);
    });
}

/// Create a new EffectCraft engine session with optional Metal GPU acceleration.
#[unsafe(no_mangle)]
pub extern "C" fn ec_session_new(use_gpu: bool) -> *mut EffectCraftSessionHandle {
    match catch_unwind(|| Box::new(EffectCraftSessionHandle { inner: IosSession::new(use_gpu) })) {
        Ok(boxed) => Box::into_raw(boxed),
        Err(_) => ptr::null_mut(),
    }
}

/// Free a session created by `ec_session_new`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ec_session_free(handle: *mut EffectCraftSessionHandle) {
    if handle.is_null() {
        return;
    }
    let _ = catch_unwind(AssertUnwindSafe(|| {
        drop(unsafe { Box::from_raw(handle) });
    }));
}

/// Execute any EffectCraft engine command with JSON parameters.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ec_execute(
    handle: *mut EffectCraftSessionHandle,
    command_id: *const c_char,
    params_json: *const c_char,
) -> *mut c_char {
    match catch_unwind(AssertUnwindSafe(|| {
        let Some(session) = (unsafe { handle.as_ref() }) else {
            return err_envelope("null session handle");
        };
        let Some(cmd) = (unsafe { opt_str(command_id) }) else {
            return err_envelope("invalid or null command_id");
        };
        let params_str = unsafe { opt_str(params_json) }.unwrap_or("{}");
        let params: Value = match serde_json::from_str(params_str) {
            Ok(v) => v,
            Err(e) => return err_envelope(format!("invalid params_json: {e}")),
        };
        match session.inner.execute(cmd, params) {
            Ok(val) => ok_envelope(val),
            Err(e) => err_envelope(e),
        }
    })) {
        Ok(ptr) => ptr,
        Err(_) => err_envelope("internal panic while executing command"),
    }
}

/// Fetch a batched snapshot of the studio state for SwiftUI.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ec_get_snapshot(handle: *mut EffectCraftSessionHandle) -> *mut c_char {
    match catch_unwind(AssertUnwindSafe(|| {
        let Some(session) = (unsafe { handle.as_ref() }) else {
            return err_envelope("null session handle");
        };
        match session.inner.snapshot() {
            Ok(val) => ok_envelope(val),
            Err(e) => err_envelope(e),
        }
    })) {
        Ok(ptr) => ptr,
        Err(_) => err_envelope("internal panic while building studio snapshot"),
    }
}

/// List built-in EffectCraft effects (308+ effects) with categories and parameter metadata.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ec_list_effects(handle: *mut EffectCraftSessionHandle, filter: *const c_char) -> *mut c_char {
    match catch_unwind(AssertUnwindSafe(|| {
        let Some(session) = (unsafe { handle.as_ref() }) else {
            return err_envelope("null session handle");
        };
        let f = unsafe { opt_str(filter) };
        match session.inner.list_effects(f) {
            Ok(val) => ok_envelope(val),
            Err(e) => err_envelope(e),
        }
    })) {
        Ok(ptr) => ptr,
        Err(_) => err_envelope("internal panic while listing effects"),
    }
}

/// Render a composition frame into an RGBA8 buffer.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ec_render_frame(
    handle: *mut EffectCraftSessionHandle,
    comp_id: u64,
    time_seconds: f64,
    max_side: u32,
    transparent: bool,
) -> ECFrameBuffer {
    match catch_unwind(AssertUnwindSafe(|| {
        let Some(session) = (unsafe { handle.as_ref() }) else {
            return ECFrameBuffer::from_error("null session handle");
        };
        match session.inner.render_frame(comp_id, time_seconds, max_side, transparent) {
            Ok(frame) => ECFrameBuffer::from_frame(frame),
            Err(e) => ECFrameBuffer::from_error(e),
        }
    })) {
        Ok(buf) => buf,
        Err(_) => ECFrameBuffer::from_error("internal panic while rendering frame"),
    }
}

/// Render a project item thumbnail into an RGBA8 buffer.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ec_render_thumbnail(
    handle: *mut EffectCraftSessionHandle,
    item_id: u64,
    time_seconds: f64,
    max_side: u32,
) -> ECFrameBuffer {
    match catch_unwind(AssertUnwindSafe(|| {
        let Some(session) = (unsafe { handle.as_ref() }) else {
            return ECFrameBuffer::from_error("null session handle");
        };
        match session.inner.render_thumbnail(item_id, time_seconds, max_side) {
            Ok(frame) => ECFrameBuffer::from_frame(frame),
            Err(e) => ECFrameBuffer::from_error(e),
        }
    })) {
        Ok(buf) => buf,
        Err(_) => ECFrameBuffer::from_error("internal panic while rendering thumbnail"),
    }
}

/// Export the active composition to disk in the given format.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ec_export_comp(
    handle: *mut EffectCraftSessionHandle,
    output_path: *const c_char,
    format: *const c_char,
    resolution_div: u32,
    start_sec: f64,
    end_sec: f64,
) -> *mut c_char {
    match catch_unwind(AssertUnwindSafe(|| {
        let Some(session) = (unsafe { handle.as_ref() }) else {
            return err_envelope("null session handle");
        };
        let Some(path) = (unsafe { opt_str(output_path) }) else {
            return err_envelope("missing output_path");
        };
        let fmt = unsafe { opt_str(format) }.unwrap_or("h264");
        match session.inner.export_comp(path, fmt, resolution_div, start_sec, end_sec) {
            Ok(val) => ok_envelope(val),
            Err(e) => err_envelope(e),
        }
    })) {
        Ok(ptr) => ptr,
        Err(_) => err_envelope("internal panic while exporting composition"),
    }
}

/// Poll background render progress.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ec_poll_render_progress(handle: *mut EffectCraftSessionHandle) -> *mut c_char {
    match catch_unwind(AssertUnwindSafe(|| {
        let Some(session) = (unsafe { handle.as_ref() }) else {
            return err_envelope("null session handle");
        };
        match session.inner.poll_render_progress() {
            Ok(val) => ok_envelope(val),
            Err(e) => err_envelope(e),
        }
    })) {
        Ok(ptr) => ptr,
        Err(_) => err_envelope("internal panic while polling render progress"),
    }
}

/// Purge in-memory caches on iOS memory warnings.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ec_purge_caches(handle: *mut EffectCraftSessionHandle) {
    let _ = catch_unwind(AssertUnwindSafe(|| {
        if let Some(session) = unsafe { handle.as_ref() } {
            session.inner.purge_caches();
        }
    }));
}

/// Free a C string allocated by this library.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ec_string_free(ptr: *mut c_char) {
    if ptr.is_null() {
        return;
    }
    let _ = catch_unwind(AssertUnwindSafe(|| {
        drop(unsafe { CString::from_raw(ptr) });
    }));
}

/// Free pixel memory and optional error string owned by an `ECFrameBuffer`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ec_frame_free(frame: ECFrameBuffer) {
    let _ = catch_unwind(AssertUnwindSafe(|| {
        if !frame.data.is_null() && frame.len > 0 {
            drop(unsafe { Vec::from_raw_parts(frame.data, frame.len, frame.len) });
        }
        if !frame.error.is_null() {
            drop(unsafe { CString::from_raw(frame.error) });
        }
    }));
}

/// Extract clean pre-Roto RGBA8 layer source pixels at `frame_index` for Apple Vision / Auto Roto.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ec_render_layer_source(
    handle: *mut EffectCraftSessionHandle,
    layer_id: u64,
    frame_index: i64,
    max_side: u32,
) -> ECFrameBuffer {
    match catch_unwind(AssertUnwindSafe(|| {
        let Some(session) = (unsafe { handle.as_ref() }) else {
            return ECFrameBuffer::from_error("null session handle");
        };
        match session.inner.render_layer_source(layer_id, frame_index, max_side) {
            Ok(frame) => ECFrameBuffer::from_frame(frame),
            Err(e) => ECFrameBuffer::from_error(e),
        }
    })) {
        Ok(buf) => buf,
        Err(_) => ECFrameBuffer::from_error("internal panic while rendering layer source"),
    }
}

/// Query layer Roto metadata, frame limits, current layer frame, and per-frame tracking trust.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ec_roto_layer_info(
    handle: *mut EffectCraftSessionHandle,
    layer_id: u64,
) -> *mut c_char {
    match catch_unwind(AssertUnwindSafe(|| {
        let Some(session) = (unsafe { handle.as_ref() }) else {
            return err_envelope("null session handle");
        };
        match session.inner.roto_layer_info(layer_id) {
            Ok(val) => ok_envelope(val),
            Err(e) => err_envelope(e),
        }
    })) {
        Ok(ptr) => ptr,
        Err(_) => err_envelope("internal panic while querying roto layer info"),
    }
}

/// Inject tracked per-frame mattes into the layer's native `ec.matte.rotobrush` TrackCache.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ec_roto_apply_tracked_mattes(
    handle: *mut EffectCraftSessionHandle,
    payload_json: *const c_char,
) -> *mut c_char {
    match catch_unwind(AssertUnwindSafe(|| {
        let Some(session) = (unsafe { handle.as_ref() }) else {
            return err_envelope("null session handle");
        };
        let payload_str = unsafe { opt_str(payload_json) }.unwrap_or("{}");
        let payload: Value = match serde_json::from_str(payload_str) {
            Ok(v) => v,
            Err(e) => return err_envelope(format!("invalid payload_json: {e}")),
        };
        match session.inner.apply_tracked_mattes(payload) {
            Ok(val) => ok_envelope(val),
            Err(e) => err_envelope(e),
        }
    })) {
        Ok(ptr) => ptr,
        Err(_) => err_envelope("internal panic while applying tracked mattes"),
    }
}

/// Run pure-Rust bidirectional temporal object tracking (fallback & validation).
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ec_roto_auto_track(
    handle: *mut EffectCraftSessionHandle,
    payload_json: *const c_char,
) -> *mut c_char {
    match catch_unwind(AssertUnwindSafe(|| {
        let Some(session) = (unsafe { handle.as_ref() }) else {
            return err_envelope("null session handle");
        };
        let payload_str = unsafe { opt_str(payload_json) }.unwrap_or("{}");
        let payload: Value = match serde_json::from_str(payload_str) {
            Ok(v) => v,
            Err(e) => return err_envelope(format!("invalid payload_json: {e}")),
        };
        match session.inner.auto_track_rust(payload) {
            Ok(val) => ok_envelope(val),
            Err(e) => err_envelope(e),
        }
    })) {
        Ok(ptr) => ptr,
        Err(_) => err_envelope("internal panic while running auto roto track"),
    }
}
