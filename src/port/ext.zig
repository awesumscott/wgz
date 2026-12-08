//! wgz's entry points beyond webgpu.h: the functions of the features that have no `webgpu.h` call (docs/design/native-features.md,
//! "Entry points"). wgz and the port are one compilation, so `gpu.zig` calls them as Zig through its `wgz_port` import, with no C
//! ABI. Each starts with `require`, which stops a call whose feature the device was not created with before it reaches the
//! driver. Vulkan with a feature that is not enabled is undefined behaviour, so the check is kept in every build, like object
//! state and bounds; only its report is validation's. The entry points arrive with the slices of their features. The composition
//! surface's two (`docs/design/d3d12-backend.md`, "Surfaces") need no feature.
const std = @import("std");
const c = @import("c");
const errors = @import("errors.zig");
const object = @import("object.zig");
const adapter_mod = @import("adapter.zig");
const encoder_mod = @import("encoder.zig");
const Device = @import("device.zig").Device;
const QuerySet = @import("query.zig").QuerySet;
const Surface = @import("surface.zig").Surface;

/// Whether `dev` was created with `feature`, which the call `op` needs. When it was not, the call must stop before the driver;
/// a validating build also reports a validation error naming the call and the feature.
pub fn require(dev: *Device, feature: adapter_mod.Feature, comptime op: []const u8) bool {
    if (dev.features.contains(feature)) return true;
    if (errors.validation) dev.fail(.validation, op, "the device was not created with the feature {t}", .{feature});
    return false;
}

/// Writes a timestamp into query `index` of `query_set` when the GPU reaches this point of the render pass
/// (`timestamp_query_inside_passes`). The pass must write nothing else into that query; the errors go to the pass's encoder.
pub fn renderPassWriteTimestamp(pass: c.WGPURenderPassEncoder, query_set: c.WGPUQuerySet, index: u32) void {
    const op = "wgzRenderPassWriteTimestamp";
    const p = object.cast(encoder_mod.RenderPassEncoder, pass, op);
    if (!require(p.encoder.device, .timestamp_query_inside_passes, op)) return;
    p.writeTimestamp(object.cast(QuerySet, query_set, op), index);
}

/// Writes a timestamp into query `index` of `query_set` when the GPU reaches this point of the compute pass
/// (`timestamp_query_inside_passes`). The pass must write nothing else into that query; the errors go to the pass's encoder.
pub fn computePassWriteTimestamp(pass: c.WGPUComputePassEncoder, query_set: c.WGPUQuerySet, index: u32) void {
    const op = "wgzComputePassWriteTimestamp";
    const p = object.cast(encoder_mod.ComputePassEncoder, pass, op);
    if (!require(p.encoder.device, .timestamp_query_inside_passes, op)) return;
    p.writeTimestamp(object.cast(QuerySet, query_set, op), index);
}

/// The DXGI composition swapchain (`IDXGISwapChain1*`) of a composition surface (`WgzSurfaceSourceComposition`), as a new
/// reference the caller releases, for the host to attach on its UI thread; null before the first configure and for a window's
/// surface. Any thread.
pub fn surfaceCompositionSwapChain(surface: c.WGPUSurface) ?*anyopaque {
    return object.cast(Surface, surface, "wgzSurfaceCompositionSwapChain").native.hal.compositionSwapChain();
}

/// Sets the scale the host shows a composition surface at (its DPI scale, `x` by `y`, each positive and finite, else ignored):
/// the swapchain takes the inverse as its transform by the next acquire. Nothing for a window's surface. Any thread.
pub fn surfaceSetCompositionScale(surface: c.WGPUSurface, x: f32, y: f32) void {
    object.cast(Surface, surface, "wgzSurfaceSetCompositionScale").native.hal.setCompositionScale(x, y);
}
