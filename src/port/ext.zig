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
const Buffer = @import("buffer.zig").Buffer;
const RenderPassEncoder = encoder_mod.RenderPassEncoder;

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

/// Draws `max_count` records of indirect draw arguments packed from `offset` of `buffer`, as that many `drawIndirect`s would
/// (`multi_draw_indirect`); at most `deviceNativeLimits().max_multi_draw_count`. The errors go to the pass's encoder.
pub fn renderPassMultiDrawIndirect(pass: c.WGPURenderPassEncoder, buffer: c.WGPUBuffer, offset: u64, max_count: u32) void {
    multiDraw("wgzRenderPassMultiDrawIndirect", .draw, pass, buffer, offset, max_count, null, 0);
}

/// As `renderPassMultiDrawIndirect`, of indexed draw arguments (`drawIndexedIndirect`).
pub fn renderPassMultiDrawIndexedIndirect(pass: c.WGPURenderPassEncoder, buffer: c.WGPUBuffer, offset: u64, max_count: u32) void {
    multiDraw("wgzRenderPassMultiDrawIndexedIndirect", .draw_indexed, pass, buffer, offset, max_count, null, 0);
}

/// As `renderPassMultiDrawIndirect`, drawing as many of the `max_count` records as the 32-bit word at `count_offset` of
/// `count_buffer` says when the GPU reads it (`multi_draw_indirect_count`).
pub fn renderPassMultiDrawIndirectCount(pass: c.WGPURenderPassEncoder, buffer: c.WGPUBuffer, offset: u64, count_buffer: c.WGPUBuffer, count_offset: u64, max_count: u32) void {
    multiDraw("wgzRenderPassMultiDrawIndirectCount", .draw, pass, buffer, offset, max_count, count_buffer, count_offset);
}

/// As `renderPassMultiDrawIndirectCount`, of indexed draw arguments.
pub fn renderPassMultiDrawIndexedIndirectCount(pass: c.WGPURenderPassEncoder, buffer: c.WGPUBuffer, offset: u64, count_buffer: c.WGPUBuffer, count_offset: u64, max_count: u32) void {
    multiDraw("wgzRenderPassMultiDrawIndexedIndirectCount", .draw_indexed, pass, buffer, offset, max_count, count_buffer, count_offset);
}

/// A multi-draw of `what`, with a count buffer when `count_buffer` is not null; it needs `multi_draw_indirect`, and with a count
/// `multi_draw_indirect_count`.
fn multiDraw(comptime op: []const u8, comptime what: encoder_mod.IndirectKind, pass: c.WGPURenderPassEncoder, buffer: c.WGPUBuffer, offset: u64, max_count: u32, count_buffer: c.WGPUBuffer, count_offset: u64) void {
    const p = object.cast(RenderPassEncoder, pass, op);
    if (!require(p.encoder.device, if (count_buffer != null) .multi_draw_indirect_count else .multi_draw_indirect, op)) return;
    const count: ?encoder_mod.IndirectCount = if (count_buffer != null) .{ .buffer = object.cast(Buffer, count_buffer, op), .offset = count_offset } else null;
    p.multiDraw(op, what, object.cast(Buffer, buffer, op), offset, max_count, count);
}

/// The limits of the native features on `device` (0 for a feature it was not created with).
pub fn deviceNativeLimits(device: c.WGPUDevice) adapter_mod.NativeLimits {
    return object.cast(Device, device, "wgzDeviceNativeLimits").native_limits;
}

/// The pipeline cache of `device` as the bytes a consumer keeps for a later device's `WgzDevicePipelineCache`, allocated from
/// `gpa`; empty when the device was made without one (docs/design/native-features.md, N9).
pub fn devicePipelineCacheData(device: c.WGPUDevice, gpa: std.mem.Allocator) std.mem.Allocator.Error![]u8 {
    return object.cast(Device, device, "wgzDevicePipelineCacheData").pipelineCacheData(gpa);
}
