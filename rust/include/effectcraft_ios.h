#ifndef EFFECTCRAFT_IOS_H
#define EFFECTCRAFT_IOS_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Opaque handle to a thread-safe EffectCraft engine session (Metal GPU + pure-Rust codecs).
typedef struct EffectCraftSessionHandle EffectCraftSessionHandle;

/// Rendered RGBA8 frame buffer owned by Rust; release with `ec_frame_free`.
typedef struct ECFrameBuffer {
    uint32_t width;
    uint32_t height;
    uint8_t *data;
    size_t len;
    double render_ms;
    bool used_gpu;
    char *error;
} ECFrameBuffer;

/// Configure sandbox-safe config and font directories on iOS before creating a session.
/// Pass NULL to skip setting either directory.
void ec_init_environment(const char *config_dir, const char *fonts_dir);

/// Create a new EffectCraft session.
/// When `use_gpu` is true, initializes the wgpu Metal compositor on iOS with automatic CPU fallback.
EffectCraftSessionHandle *ec_session_new(bool use_gpu);

/// Destroy a session handle and free all associated caches and GPU resources.
void ec_session_free(EffectCraftSessionHandle *handle);

/// Execute any EffectCraft engine command (e.g. "layer.newText", "effect.apply", "prop.set")
/// with JSON parameters. Returns a heap-allocated JSON envelope `{"ok":true,"data":...}` or
/// `{"ok":false,"error":"..."}`. Free with `ec_string_free`.
char *ec_execute(
    EffectCraftSessionHandle *handle,
    const char *command_id,
    const char *params_json
);

/// Fetch a batched studio snapshot (project summary, active comp, layers, selected layer
/// property tree, undo/redo stacks, GPU backend status, render queue progress) in one FFI call.
/// Free with `ec_string_free`.
char *ec_get_snapshot(EffectCraftSessionHandle *handle);

/// List all built-in EffectCraft effects (308+ effects) with category, GPU flag, and parameters.
/// Pass NULL or "" for `filter` to return all effects. Free with `ec_string_free`.
char *ec_list_effects(EffectCraftSessionHandle *handle, const char *filter);

/// Render a composition frame at `time_seconds` into an RGBA8 buffer.
/// Pass `comp_id = 0` to render the active composition.
/// Pass `max_side = 0` for full composition resolution.
/// Free the returned buffer with `ec_frame_free`.
ECFrameBuffer ec_render_frame(
    EffectCraftSessionHandle *handle,
    uint64_t comp_id,
    double time_seconds,
    uint32_t max_side,
    bool transparent
);

/// Render a thumbnail for a project item (comp or footage) with longest side <= `max_side`.
/// Free the returned buffer with `ec_frame_free`.
ECFrameBuffer ec_render_thumbnail(
    EffectCraftSessionHandle *handle,
    uint64_t item_id,
    double time_seconds,
    uint32_t max_side
);

/// Queue and export the active composition to `output_path` using the given format
/// ("h264", "hevc", "av1", "prores", "webm", "gif", "png", "jpeg", "wav", "lottie").
/// `resolution_div`: 1 = full, 2 = half, 3 = third, 4 = quarter.
/// Pass `start_sec < 0` or `end_sec < 0` to export the full composition / work area.
/// Free with `ec_string_free`.
char *ec_export_comp(
    EffectCraftSessionHandle *handle,
    const char *output_path,
    const char *format,
    uint32_t resolution_div,
    double start_sec,
    double end_sec
);

/// Poll the active background render queue job progress. Free with `ec_string_free`.
char *ec_poll_render_progress(EffectCraftSessionHandle *handle);

/// Purge in-memory layer & frame caches (call on iOS memory warnings).
void ec_purge_caches(EffectCraftSessionHandle *handle);

/// Free a C string returned by any `ec_*` function.
void ec_string_free(char *ptr);

/// Free the pixel buffer and optional error string inside an `ECFrameBuffer`.
void ec_frame_free(ECFrameBuffer frame);

/// Extract clean pre-Roto RGBA8 layer source pixels at `frame_index` (for Apple Vision & Auto Roto).
/// Free the returned buffer with `ec_frame_free`.
ECFrameBuffer ec_render_layer_source(
    EffectCraftSessionHandle *handle,
    uint64_t layer_id,
    int64_t frame_index,
    uint32_t max_side
);

/// Query layer Roto metadata, frame limits, current layer frame, and per-frame tracking trust.
/// Free with `ec_string_free`.
char *ec_roto_layer_info(
    EffectCraftSessionHandle *handle,
    uint64_t layer_id
);

/// Inject tracked per-frame mattes into the layer's native `ec.matte.rotobrush` TrackCache.
/// Free with `ec_string_free`.
char *ec_roto_apply_tracked_mattes(
    EffectCraftSessionHandle *handle,
    const char *payload_json
);

/// Run pure-Rust bidirectional temporal object tracking (fallback & validation).
/// Free with `ec_string_free`.
char *ec_roto_auto_track(
    EffectCraftSessionHandle *handle,
    const char *payload_json
);

#ifdef __cplusplus
}
#endif

#endif /* EFFECTCRAFT_IOS_H */
