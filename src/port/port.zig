//! Zig implementation of webgpu.h, imported by wgz in place of libwgpu_native.a by `-Dgpu-impl=port`. Instance, adapter, device
//! and queue, buffers, copies, submission, shader modules, bind groups, compute and render pipelines with draws run on Vulkan (`docs/design/vulkan-backend.md`); every other function is still a stub that panics naming itself,
//! and a slice of the backend replaces them one by one.
//!
//! The set of functions is every `wgpu*` symbol wgz calls on native targets (webgpu.h, plus the two wgpu-native extensions
//! `wgpuDevicePoll` and `wgpuQueueGetTimestampPeriod` from wgpu.h). Completeness is checked three ways:
//! a missing function is a link error in the port build; a function whose type differs from the translated header's is a
//! compile error (the comptime block below); and `tools/check_imports.zig --port` compares the `pub export fn` lines of this
//! file with the imports of the web-coverage wasm, the same list the JS shim is measured against.
//! Keep one `pub export fn wgpuName(` per function: that tool reads this file as text.
const std = @import("std");
const c = @import("c");
const object = @import("object.zig");
const adapter_mod = @import("adapter.zig");
const instance_mod = @import("instance.zig");
const device_mod = @import("device.zig");
const buffer_mod = @import("buffer.zig");
const encoder_mod = @import("encoder.zig");
const queue_mod = @import("queue.zig");
const texture_mod = @import("texture.zig");
const surface_mod = @import("surface.zig");
const layout_mod = @import("layout.zig");
const shader_mod = @import("shader.zig");
const bind_group_mod = @import("bind_group.zig");
const pipeline_mod = @import("pipeline.zig");
const render_pipeline_mod = @import("render_pipeline.zig");
const sampler_mod = @import("sampler.zig");

/// wgz's entry points beyond webgpu.h, which `gpu.zig` calls as Zig (docs/design/native-features.md, "Entry points").
pub const ext = @import("ext.zig");

/// The backends compiled in (`-Dgpu-backends`), as `WGPUBackendType`s, Vulkan first.
pub const backends: []const c.WGPUBackendType = blk: {
    const hal = @import("hal.zig");
    var list: [hal.compiled.len]c.WGPUBackendType = undefined;
    for (hal.compiled, &list) |b, *out| out.* = switch (b) {
        .vulkan => c.WGPUBackendType_Vulkan,
        .d3d12 => c.WGPUBackendType_D3D12,
    };
    const done = list;
    break :blk &done;
};

/// Test builds only: what wgz's own suites use to run the port on its fake driver (`testing.zig`); empty in any other build.
pub const testing = if (@import("builtin").is_test) @import("testing.zig") else struct {};

const Buffer = buffer_mod.Buffer;
const Texture = texture_mod.Texture;
const TextureView = texture_mod.TextureView;
const CommandEncoder = encoder_mod.CommandEncoder;
const CommandBuffer = encoder_mod.CommandBuffer;
const RenderPassEncoder = encoder_mod.RenderPassEncoder;
const ComputePassEncoder = encoder_mod.ComputePassEncoder;
const BindGroupLayout = layout_mod.BindGroupLayout;
const PipelineLayout = layout_mod.PipelineLayout;
const ShaderModule = shader_mod.ShaderModule;
const BindGroup = bind_group_mod.BindGroup;
const ComputePipeline = pipeline_mod.ComputePipeline;
const RenderPipeline = render_pipeline_mod.RenderPipeline;
const Sampler = sampler_mod.Sampler;
const QuerySet = @import("query.zig").QuerySet;
const Instance = instance_mod.Instance;
const Adapter = adapter_mod.Adapter;
const Device = device_mod.Device;
const Queue = device_mod.Queue;
const Surface = surface_mod.Surface;

/// Allocates the strings of `wgpuAdapterGetInfo` and the arrays of `wgpuSurfaceGetCapabilities`, which their `FreeMembers` free
/// without any handle to find an allocator by.
const info_allocator = std.heap.smp_allocator;

/// Panic message of the stub for `name`.
pub fn notImplementedMessage(comptime name: []const u8) []const u8 {
    return "wgz port: " ++ name ++ " not implemented";
}

fn notImplemented(comptime name: []const u8) noreturn {
    @panic(notImplementedMessage(name));
}

// Each export has exactly the translated header's type, so a drift between the two is a compile error here.
comptime {
    for (@typeInfo(@This()).@"struct".decl_names) |d| {
        if (!std.mem.startsWith(u8, d, "wgpu")) continue;
        if (@TypeOf(@field(@This(), d)) != @TypeOf(@field(c, d))) @compileError("wgz port: " ++ d ++ " differs from the header's type");
    }
}

// Their tests run on every `zig build test`.
test {
    _ = @import("vulkan/instance.zig");
    _ = @import("vulkan/adapter.zig");
    _ = @import("vulkan/device.zig");
    _ = @import("vulkan/buffer.zig");
    _ = @import("vulkan/texture.zig");
    _ = @import("vulkan/sampler.zig");
    _ = @import("vulkan/layout.zig");
    _ = @import("vulkan/bind_group.zig");
    _ = @import("vulkan/pipeline.zig");
    _ = @import("vulkan/surface.zig");
    _ = @import("vulkan/commands.zig");
    _ = @import("vulkan/render_pass.zig");
    if (@import("hal.zig").has_d3d12) {
        _ = @import("d3d12/instance.zig");
        _ = @import("d3d12/adapter.zig");
        _ = @import("d3d12/device.zig");
        _ = @import("d3d12/sync.zig");
        _ = @import("d3d12/surface.zig");
        _ = @import("d3d12/commands.zig");
        _ = @import("d3d12/texture.zig");
        _ = @import("d3d12/buffer.zig");
        _ = @import("d3d12/format.zig");
        _ = @import("d3d12/copy.zig");
        _ = @import("d3d12/binding.zig");
        _ = @import("d3d12/pipeline.zig");
    }
    // The D3D12 suites, on its fake and the system's D3D12, only in the port's own test build, which alone imports what they need:
    // `wgsl`, the emitter's code their fake reads DXIL containers with (a `wgz` test build has those files in its root module), and
    // `d3d12_test_shaders`, the shader set their compute suite runs.
    if (@import("hal.zig").has_d3d12 and @import("port_backends").unit_tests) {
        _ = @import("d3d12/driver_tests.zig");
        _ = @import("d3d12/fault_tests.zig");
        _ = @import("d3d12/surface_tests.zig");
        _ = @import("d3d12/buffer_tests.zig");
        _ = @import("d3d12/binding_tests.zig");
        _ = @import("d3d12/texture_tests.zig");
        _ = @import("d3d12/compute_tests.zig");
        _ = @import("d3d12/render_tests.zig");
        _ = @import("d3d12/pipeline_cache_tests.zig");
    }
    _ = @import("object.zig");
    _ = @import("pipeline_cache.zig");
    _ = @import("vulkan/occlusion_tests.zig");
    _ = @import("vulkan/pipeline_cache_tests.zig");
    _ = @import("errors.zig");
    _ = @import("events.zig");
    _ = @import("adapter.zig");
    _ = @import("alloc.zig");
    _ = @import("state.zig");
    _ = @import("vulkan/sync.zig");
    _ = @import("format.zig");
    _ = @import("vulkan/format.zig");
    _ = @import("buffer.zig");
    _ = @import("texture.zig");
    _ = @import("encoder.zig");
    _ = @import("carray.zig");
    _ = @import("queue.zig");
    _ = @import("vulkan/driver_tests.zig");
    _ = @import("panic_tests.zig");
    _ = @import("vulkan/buffer_tests.zig");
    _ = @import("vulkan/texture_tests.zig");
    _ = @import("vulkan/copy_tests.zig");
    _ = @import("vulkan/pass_tests.zig");
    _ = @import("vulkan/review_tests.zig");
    _ = @import("vulkan/texture_fault_tests.zig");
    _ = @import("vulkan/driver_fault_tests.zig");
    _ = @import("surface.zig");
    _ = @import("vulkan/surface_tests.zig");
    _ = @import("layout.zig");
    _ = @import("shader.zig");
    _ = @import("bind_group.zig");
    _ = @import("pipeline.zig");
    _ = @import("render_pipeline.zig");
    _ = @import("sampler.zig");
    _ = @import("query.zig");
    _ = @import("vulkan/query_tests.zig");
    _ = @import("vulkan/trace_tests.zig");
    _ = @import("vulkan/render_pass_tests.zig");
    _ = ext;
    _ = @import("vulkan/compute_tests.zig");
    _ = @import("vulkan/immediates_tests.zig");
    _ = @import("indirect.zig");
    _ = @import("indirect_prepass_tests.zig");
    _ = @import("vulkan/indirect_tests.zig");
    _ = @import("vulkan/render_tests.zig");
    _ = @import("vulkan/depth_tests.zig");
    _ = @import("vulkan/sampling_tests.zig");
    _ = @import("vulkan/binding_array_tests.zig");
    _ = @import("vulkan/raster_feature_tests.zig");
    _ = @import("vulkan/f16_tests.zig");
    _ = @import("vulkan/int64_tests.zig");
    _ = @import("vulkan/subgroup_tests.zig");
}

test "stub message names the function" {
    try std.testing.expectEqualStrings("wgz port: wgpuFoo not implemented", notImplementedMessage("wgpuFoo"));
}

test "every export is a stub the header declares" {
    inline for (@typeInfo(@This()).@"struct".decl_names) |d| {
        if (comptime std.mem.startsWith(u8, d, "wgpu")) try std.testing.expect(@hasDecl(c, d));
    }
}

/// Fills `info` from the physical device; its strings are owned by the caller until `wgpuAdapterInfoFreeMembers`.
pub export fn wgpuAdapterGetInfo(adapter: ?*c.struct_WGPUAdapterImpl, info: [*c]c.struct_WGPUAdapterInfo) callconv(.c) c_uint {
    const a = object.cast(Adapter, adapter, "wgpuAdapterGetInfo");
    const next = info.*.nextInChain; // the caller's chain is not ours to overwrite
    info.* = adapter_mod.fillInfo(info_allocator, a.hal.identity()) catch return c.WGPUStatus_Error;
    info.*.nextInChain = next;
    return c.WGPUStatus_Success;
}

/// Writes the limits the adapter reports.
pub export fn wgpuAdapterGetLimits(adapter: ?*c.struct_WGPUAdapterImpl, limits: [*c]c.struct_WGPULimits) callconv(.c) c_uint {
    const a = object.cast(Adapter, adapter, "wgpuAdapterGetLimits");
    const next = limits.*.nextInChain;
    limits.* = a.limits;
    limits.*.nextInChain = next;
    return c.WGPUStatus_Success;
}

/// Whether the adapter reports `feature`.
pub export fn wgpuAdapterHasFeature(adapter: ?*c.struct_WGPUAdapterImpl, feature: c_uint) callconv(.c) u32 {
    return @intFromBool(object.cast(Adapter, adapter, "wgpuAdapterHasFeature").hasFeature(feature));
}

/// Frees the strings `wgpuAdapterGetInfo` allocated.
pub export fn wgpuAdapterInfoFreeMembers(info: c.struct_WGPUAdapterInfo) callconv(.c) void {
    adapter_mod.freeInfo(info_allocator, info);
}

/// Drops a reference to the adapter.
pub export fn wgpuAdapterRelease(adapter: ?*c.struct_WGPUAdapterImpl) callconv(.c) void {
    object.release(object.cast(Adapter, adapter, "wgpuAdapterRelease"));
}

/// Creates a device on the adapter; the callback fires per its mode.
pub export fn wgpuAdapterRequestDevice(adapter: ?*c.struct_WGPUAdapterImpl, descriptor: [*c]const c.struct_WGPUDeviceDescriptor, callback: c.struct_WGPURequestDeviceCallbackInfo) callconv(.c) c.struct_WGPUFuture {
    const a = object.cast(Adapter, adapter, "wgpuAdapterRequestDevice");
    const d: ?*const c.struct_WGPUDeviceDescriptor = descriptor;
    return a.requestDevice(d, callback);
}

/// Drops a reference to the bind group layout.
pub export fn wgpuBindGroupLayoutRelease(layout: ?*c.struct_WGPUBindGroupLayoutImpl) callconv(.c) void {
    object.release(object.cast(BindGroupLayout, layout, "wgpuBindGroupLayoutRelease"));
}

/// Drops a reference to the bind group.
pub export fn wgpuBindGroupRelease(group: ?*c.struct_WGPUBindGroupImpl) callconv(.c) void {
    object.release(object.cast(BindGroup, group, "wgpuBindGroupRelease"));
}

/// Marks the buffer destroyed: a pending map aborts and the memory is freed once the GPU is done with it.
pub export fn wgpuBufferDestroy(buffer: ?*c.struct_WGPUBufferImpl) callconv(.c) void {
    object.cast(Buffer, buffer, "wgpuBufferDestroy").destroyNow();
}

/// The mapped bytes at `offset`, or null when the buffer is not mapped there.
pub export fn wgpuBufferGetConstMappedRange(buffer: ?*c.struct_WGPUBufferImpl, offset: usize, size: usize) callconv(.c) ?*const anyopaque {
    return object.cast(Buffer, buffer, "wgpuBufferGetConstMappedRange").mappedRange(offset, size, false);
}

/// The writable mapped bytes at `offset`, or null (a read mapping is not writable).
pub export fn wgpuBufferGetMappedRange(buffer: ?*c.struct_WGPUBufferImpl, offset: usize, size: usize) callconv(.c) ?*anyopaque {
    return object.cast(Buffer, buffer, "wgpuBufferGetMappedRange").mappedRange(offset, size, true);
}

/// The size the buffer was created with (also for an invalid buffer).
pub export fn wgpuBufferGetSize(buffer: ?*c.struct_WGPUBufferImpl) callconv(.c) u64 {
    return object.cast(Buffer, buffer, "wgpuBufferGetSize").size;
}

/// Starts a map; the callback fires from `processEvents` or `poll`, never inside the call (except a failed start in
/// `AllowSpontaneous` mode).
pub export fn wgpuBufferMapAsync(buffer: ?*c.struct_WGPUBufferImpl, mode: u64, offset: usize, size: usize, callback: c.struct_WGPUBufferMapCallbackInfo) callconv(.c) c.struct_WGPUFuture {
    return object.cast(Buffer, buffer, "wgpuBufferMapAsync").mapAsync(mode, offset, size, callback);
}

/// Drops a reference; the last one aborts a pending map before the buffer is freed.
pub export fn wgpuBufferRelease(buffer: ?*c.struct_WGPUBufferImpl) callconv(.c) void {
    object.cast(Buffer, buffer, "wgpuBufferRelease").releasePublic();
}

/// Ends a mapping, or aborts a pending map.
pub export fn wgpuBufferUnmap(buffer: ?*c.struct_WGPUBufferImpl) callconv(.c) void {
    object.cast(Buffer, buffer, "wgpuBufferUnmap").unmap();
}

/// Drops a reference to the command buffer.
pub export fn wgpuCommandBufferRelease(command_buffer: ?*c.struct_WGPUCommandBufferImpl) callconv(.c) void {
    object.release(object.cast(CommandBuffer, command_buffer, "wgpuCommandBufferRelease"));
}

/// Starts a compute pass. The encoder is locked until the pass ends; a pass that cannot start ignores its commands, and the encoder
/// reports the error at finish.
pub export fn wgpuCommandEncoderBeginComputePass(encoder: ?*c.struct_WGPUCommandEncoderImpl, descriptor: [*c]const c.struct_WGPUComputePassDescriptor) callconv(.c) ?*c.struct_WGPUComputePassEncoderImpl {
    const e = object.cast(CommandEncoder, encoder, "wgpuCommandEncoderBeginComputePass");
    const d: ?*const c.struct_WGPUComputePassDescriptor = descriptor;
    const pass = e.beginComputePass(d) catch return null;
    return object.handleOf(?*c.struct_WGPUComputePassEncoderImpl, pass);
}

/// Starts a render pass with color attachments. The encoder is locked until the pass ends; an invalid descriptor gives a pass that
/// ignores its commands, and the encoder reports the error at finish.
pub export fn wgpuCommandEncoderBeginRenderPass(encoder: ?*c.struct_WGPUCommandEncoderImpl, descriptor: [*c]const c.struct_WGPURenderPassDescriptor) callconv(.c) ?*c.struct_WGPURenderPassEncoderImpl {
    const e = object.cast(CommandEncoder, encoder, "wgpuCommandEncoderBeginRenderPass");
    const pass = e.beginRenderPass(descriptor) catch return null;
    return object.handleOf(?*c.struct_WGPURenderPassEncoderImpl, pass);
}

/// Records a buffer-to-buffer copy.
pub export fn wgpuCommandEncoderCopyBufferToBuffer(encoder: ?*c.struct_WGPUCommandEncoderImpl, source: ?*c.struct_WGPUBufferImpl, source_offset: u64, destination: ?*c.struct_WGPUBufferImpl, destination_offset: u64, size: u64) callconv(.c) void {
    const e = object.cast(CommandEncoder, encoder, "wgpuCommandEncoderCopyBufferToBuffer");
    e.copyBufferToBuffer(object.cast(Buffer, source, "wgpuCommandEncoderCopyBufferToBuffer"), source_offset, object.cast(Buffer, destination, "wgpuCommandEncoderCopyBufferToBuffer"), destination_offset, size);
}

fn textureSide(info: *const c.struct_WGPUTexelCopyTextureInfo, comptime op: []const u8) encoder_mod.TextureSide {
    return .{
        .texture = object.cast(Texture, info.texture, op),
        .mip = info.mipLevel,
        .origin = .{ .x = info.origin.x, .y = info.origin.y, .z = info.origin.z },
        .aspect = info.aspect,
    };
}

fn extentOf(e: *const c.struct_WGPUExtent3D) texture_mod.Triple {
    return .{ .x = e.width, .y = e.height, .z = e.depthOrArrayLayers };
}

fn layoutOf(l: c.struct_WGPUTexelCopyBufferLayout) texture_mod.DataLayout {
    return .{ .offset = l.offset, .bytes_per_row = l.bytesPerRow, .rows_per_image = l.rowsPerImage };
}

/// Records a buffer-to-texture copy (`bytesPerRow` a multiple of 256). A bad copy fails the encoder, reported at finish.
pub export fn wgpuCommandEncoderCopyBufferToTexture(encoder: ?*c.struct_WGPUCommandEncoderImpl, source: [*c]const c.struct_WGPUTexelCopyBufferInfo, destination: [*c]const c.struct_WGPUTexelCopyTextureInfo, copy_size: [*c]const c.struct_WGPUExtent3D) callconv(.c) void {
    const e = object.cast(CommandEncoder, encoder, "wgpuCommandEncoderCopyBufferToTexture");
    const buf = object.cast(Buffer, source.*.buffer, "wgpuCommandEncoderCopyBufferToTexture");
    e.copyBufferTexture(.from_buffer, buf, layoutOf(source.*.layout), textureSide(destination, "wgpuCommandEncoderCopyBufferToTexture"), extentOf(copy_size));
}

/// Records a texture-to-buffer copy (`bytesPerRow` a multiple of 256). A bad copy fails the encoder, reported at finish.
pub export fn wgpuCommandEncoderCopyTextureToBuffer(encoder: ?*c.struct_WGPUCommandEncoderImpl, source: [*c]const c.struct_WGPUTexelCopyTextureInfo, destination: [*c]const c.struct_WGPUTexelCopyBufferInfo, copy_size: [*c]const c.struct_WGPUExtent3D) callconv(.c) void {
    const e = object.cast(CommandEncoder, encoder, "wgpuCommandEncoderCopyTextureToBuffer");
    const buf = object.cast(Buffer, destination.*.buffer, "wgpuCommandEncoderCopyTextureToBuffer");
    e.copyBufferTexture(.to_buffer, buf, layoutOf(destination.*.layout), textureSide(source, "wgpuCommandEncoderCopyTextureToBuffer"), extentOf(copy_size));
}

/// Records a texture-to-texture copy. A bad copy fails the encoder, reported at finish.
pub export fn wgpuCommandEncoderCopyTextureToTexture(encoder: ?*c.struct_WGPUCommandEncoderImpl, source: [*c]const c.struct_WGPUTexelCopyTextureInfo, destination: [*c]const c.struct_WGPUTexelCopyTextureInfo, copy_size: [*c]const c.struct_WGPUExtent3D) callconv(.c) void {
    const e = object.cast(CommandEncoder, encoder, "wgpuCommandEncoderCopyTextureToTexture");
    e.copyTextureToTexture(textureSide(source, "wgpuCommandEncoderCopyTextureToTexture"), textureSide(destination, "wgpuCommandEncoderCopyTextureToTexture"), extentOf(copy_size));
}

/// Ends the recording. An encoder that hit an error reports it here and returns an invalid command buffer.
pub export fn wgpuCommandEncoderFinish(encoder: ?*c.struct_WGPUCommandEncoderImpl, _: [*c]const c.struct_WGPUCommandBufferDescriptor) callconv(.c) ?*c.struct_WGPUCommandBufferImpl {
    const cb = object.cast(CommandEncoder, encoder, "wgpuCommandEncoderFinish").finish() catch return null;
    return object.handleOf(?*c.struct_WGPUCommandBufferImpl, cb);
}

/// Drops a reference to the encoder.
pub export fn wgpuCommandEncoderRelease(encoder: ?*c.struct_WGPUCommandEncoderImpl) callconv(.c) void {
    object.release(object.cast(CommandEncoder, encoder, "wgpuCommandEncoderRelease"));
}

/// Records the copy of `query_count` timestamps from `first_query` of the set into the buffer at `destination_offset`, eight bytes
/// each; the queries nothing wrote earlier in the command buffer read as zero.
pub export fn wgpuCommandEncoderResolveQuerySet(encoder: ?*c.struct_WGPUCommandEncoderImpl, query_set: ?*c.struct_WGPUQuerySetImpl, first_query: u32, query_count: u32, destination: ?*c.struct_WGPUBufferImpl, destination_offset: u64) callconv(.c) void {
    const e = object.cast(CommandEncoder, encoder, "wgpuCommandEncoderResolveQuerySet");
    e.resolveQuerySet(object.cast(QuerySet, query_set, "wgpuCommandEncoderResolveQuerySet"), first_query, query_count, object.cast(Buffer, destination, "wgpuCommandEncoderResolveQuerySet"), destination_offset);
}

/// Records a dispatch of `x` by `y` by `z` workgroups with the pipeline and bind groups set so far.
pub export fn wgpuComputePassEncoderDispatchWorkgroups(pass: ?*c.struct_WGPUComputePassEncoderImpl, x: u32, y: u32, z: u32) callconv(.c) void {
    object.cast(ComputePassEncoder, pass, "wgpuComputePassEncoderDispatchWorkgroups").dispatch(x, y, z);
}

/// Records a dispatch whose workgroup counts the GPU reads from `indirect_buffer` at `indirect_offset` (three 32-bit words).
pub export fn wgpuComputePassEncoderDispatchWorkgroupsIndirect(pass: ?*c.struct_WGPUComputePassEncoderImpl, indirect_buffer: ?*c.struct_WGPUBufferImpl, indirect_offset: u64) callconv(.c) void {
    const op = "wgpuComputePassEncoderDispatchWorkgroupsIndirect";
    object.cast(ComputePassEncoder, pass, op).dispatchIndirect(object.cast(Buffer, indirect_buffer, op), indirect_offset);
}

/// Ends the pass, which unlocks its encoder.
pub export fn wgpuComputePassEncoderEnd(pass: ?*c.struct_WGPUComputePassEncoderImpl) callconv(.c) void {
    object.cast(ComputePassEncoder, pass, "wgpuComputePassEncoderEnd").end();
}

/// Drops a reference to the pass; one released without ending leaves its encoder failed.
pub export fn wgpuComputePassEncoderRelease(pass: ?*c.struct_WGPUComputePassEncoderImpl) callconv(.c) void {
    object.release(object.cast(ComputePassEncoder, pass, "wgpuComputePassEncoderRelease"));
}

/// Binds a group at `index` for the dispatches that follow. Dynamic offsets are not supported yet.
pub export fn wgpuComputePassEncoderSetBindGroup(pass: ?*c.struct_WGPUComputePassEncoderImpl, index: u32, group: ?*c.struct_WGPUBindGroupImpl, offset_count: usize, _: [*c]const u32) callconv(.c) void {
    object.cast(ComputePassEncoder, pass, "wgpuComputePassEncoderSetBindGroup").setBindGroup(index, object.cast(BindGroup, group, "wgpuComputePassEncoderSetBindGroup"), offset_count);
}

/// Selects the pipeline for the dispatches that follow.
pub export fn wgpuComputePassEncoderSetImmediates(pass: ?*c.struct_WGPUComputePassEncoderImpl, offset: u32, data: ?*const anyopaque, size: usize) callconv(.c) void {
    object.cast(ComputePassEncoder, pass, "wgpuComputePassEncoderSetImmediates").setImmediates(offset, data, size);
}

pub export fn wgpuComputePassEncoderSetPipeline(pass: ?*c.struct_WGPUComputePassEncoderImpl, pipeline: ?*c.struct_WGPUComputePipelineImpl) callconv(.c) void {
    object.cast(ComputePassEncoder, pass, "wgpuComputePassEncoderSetPipeline").setPipeline(object.cast(ComputePipeline, pipeline, "wgpuComputePassEncoderSetPipeline"));
}

/// A new reference to the bind group layout of group `index`; an index out of range gives an invalid layout after an error.
pub export fn wgpuComputePipelineGetBindGroupLayout(pipeline: ?*c.struct_WGPUComputePipelineImpl, index: u32) callconv(.c) ?*c.struct_WGPUBindGroupLayoutImpl {
    const l = object.cast(ComputePipeline, pipeline, "wgpuComputePipelineGetBindGroupLayout").bindGroupLayout(index) catch return null;
    return object.handleOf(?*c.struct_WGPUBindGroupLayoutImpl, l);
}

/// Drops a reference to the pipeline.
pub export fn wgpuComputePipelineRelease(pipeline: ?*c.struct_WGPUComputePipelineImpl) callconv(.c) void {
    object.release(object.cast(ComputePipeline, pipeline, "wgpuComputePipelineRelease"));
}

/// Creates an instance. A machine without Vulkan still gets one; its adapter requests answer `Unavailable`.
pub export fn wgpuCreateInstance(_: [*c]const c.struct_WGPUInstanceDescriptor) callconv(.c) ?*c.struct_WGPUInstanceImpl {
    const inst = instance_mod.createSystem() catch return null;
    return object.handleOf(?*c.struct_WGPUInstanceImpl, inst);
}

/// Creates a bind group over buffers. A descriptor that fails validation, or a pool that cannot give a set, gives an invalid group
/// after an error.
pub export fn wgpuDeviceCreateBindGroup(device: ?*c.struct_WGPUDeviceImpl, descriptor: [*c]const c.struct_WGPUBindGroupDescriptor) callconv(.c) ?*c.struct_WGPUBindGroupImpl {
    const g = BindGroup.create(object.cast(Device, device, "wgpuDeviceCreateBindGroup"), descriptor) catch return null;
    return object.handleOf(?*c.struct_WGPUBindGroupImpl, g);
}

/// Creates a bind group layout. A descriptor that fails validation gives an invalid layout after an error.
pub export fn wgpuDeviceCreateBindGroupLayout(device: ?*c.struct_WGPUDeviceImpl, descriptor: [*c]const c.struct_WGPUBindGroupLayoutDescriptor) callconv(.c) ?*c.struct_WGPUBindGroupLayoutImpl {
    const l = BindGroupLayout.create(object.cast(Device, device, "wgpuDeviceCreateBindGroupLayout"), descriptor) catch return null;
    return object.handleOf(?*c.struct_WGPUBindGroupLayoutImpl, l);
}

/// Creates a buffer. A descriptor that fails validation, or memory that cannot be had, gives an invalid buffer after an error.
pub export fn wgpuDeviceCreateBuffer(device: ?*c.struct_WGPUDeviceImpl, descriptor: [*c]const c.struct_WGPUBufferDescriptor) callconv(.c) ?*c.struct_WGPUBufferImpl {
    const d = object.cast(Device, device, "wgpuDeviceCreateBuffer");
    const b = Buffer.create(d, descriptor) catch return null;
    return object.handleOf(?*c.struct_WGPUBufferImpl, b);
}

/// Starts recording commands.
pub export fn wgpuDeviceCreateCommandEncoder(device: ?*c.struct_WGPUDeviceImpl, _: [*c]const c.struct_WGPUCommandEncoderDescriptor) callconv(.c) ?*c.struct_WGPUCommandEncoderImpl {
    const e = CommandEncoder.create(object.cast(Device, device, "wgpuDeviceCreateCommandEncoder")) catch return null;
    return object.handleOf(?*c.struct_WGPUCommandEncoderImpl, e);
}

/// Creates a compute pipeline, with the layout derived from its shader when the descriptor gives none. A descriptor that fails
/// validation gives an invalid pipeline after an error.
pub export fn wgpuDeviceCreateComputePipeline(device: ?*c.struct_WGPUDeviceImpl, descriptor: [*c]const c.struct_WGPUComputePipelineDescriptor) callconv(.c) ?*c.struct_WGPUComputePipelineImpl {
    const p = ComputePipeline.create(object.cast(Device, device, "wgpuDeviceCreateComputePipeline"), descriptor) catch return null;
    return object.handleOf(?*c.struct_WGPUComputePipelineImpl, p);
}

/// Creates a pipeline layout. A descriptor that fails validation gives an invalid layout after an error.
pub export fn wgpuDeviceCreatePipelineLayout(device: ?*c.struct_WGPUDeviceImpl, descriptor: [*c]const c.struct_WGPUPipelineLayoutDescriptor) callconv(.c) ?*c.struct_WGPUPipelineLayoutImpl {
    const l = PipelineLayout.create(object.cast(Device, device, "wgpuDeviceCreatePipelineLayout"), descriptor) catch return null;
    return object.handleOf(?*c.struct_WGPUPipelineLayoutImpl, l);
}

/// Creates a timestamp query set: valid, or invalid after an error that says why.
pub export fn wgpuDeviceCreateQuerySet(device: ?*c.struct_WGPUDeviceImpl, descriptor: [*c]const c.struct_WGPUQuerySetDescriptor) callconv(.c) ?*c.struct_WGPUQuerySetImpl {
    const q = QuerySet.create(object.cast(Device, device, "wgpuDeviceCreateQuerySet"), descriptor) catch return null;
    return object.handleOf(?*c.struct_WGPUQuerySetImpl, q);
}

/// Creates a render pipeline: valid, or invalid after an error that says why.
pub export fn wgpuDeviceCreateRenderPipeline(device: ?*c.struct_WGPUDeviceImpl, descriptor: [*c]const c.struct_WGPURenderPipelineDescriptor) callconv(.c) ?*c.struct_WGPURenderPipelineImpl {
    const p = RenderPipeline.create(object.cast(Device, device, "wgpuDeviceCreateRenderPipeline"), descriptor) catch return null;
    return object.handleOf(?*c.struct_WGPURenderPipelineImpl, p);
}

/// Creates a sampler: valid, or invalid after an error that says why.
pub export fn wgpuDeviceCreateSampler(device: ?*c.struct_WGPUDeviceImpl, descriptor: [*c]const c.struct_WGPUSamplerDescriptor) callconv(.c) ?*c.struct_WGPUSamplerImpl {
    const sampler = Sampler.create(object.cast(Device, device, "wgpuDeviceCreateSampler"), descriptor) catch return null;
    return object.handleOf(?*c.struct_WGPUSamplerImpl, sampler);
}

/// Creates a shader module from SPIR-V and the reflection chained after it. WGSL, or a descriptor without reflection, gives an
/// invalid module after an error.
pub export fn wgpuDeviceCreateShaderModule(device: ?*c.struct_WGPUDeviceImpl, descriptor: [*c]const c.struct_WGPUShaderModuleDescriptor) callconv(.c) ?*c.struct_WGPUShaderModuleImpl {
    const m = ShaderModule.create(object.cast(Device, device, "wgpuDeviceCreateShaderModule"), descriptor) catch return null;
    return object.handleOf(?*c.struct_WGPUShaderModuleImpl, m);
}

/// Creates a texture, zero-initialised. A descriptor that fails validation, or memory that cannot be had, gives an invalid texture
/// after an error.
pub export fn wgpuDeviceCreateTexture(device: ?*c.struct_WGPUDeviceImpl, descriptor: [*c]const c.struct_WGPUTextureDescriptor) callconv(.c) ?*c.struct_WGPUTextureImpl {
    const d = object.cast(Device, device, "wgpuDeviceCreateTexture");
    const t = Texture.create(d, descriptor) catch return null;
    return object.handleOf(?*c.struct_WGPUTextureImpl, t);
}

/// The device's queue, with a device reference that `wgpuQueueRelease` drops.
pub export fn wgpuDeviceGetQueue(device: ?*c.struct_WGPUDeviceImpl) callconv(.c) ?*c.struct_WGPUQueueImpl {
    const d = object.cast(Device, device, "wgpuDeviceGetQueue");
    d.retainPublic();
    return object.handleOf(?*c.struct_WGPUQueueImpl, &d.queue);
}

/// Whether the device was created with `feature`.
pub export fn wgpuDeviceHasFeature(device: ?*c.struct_WGPUDeviceImpl, feature: c_uint) callconv(.c) u32 {
    const d = object.cast(Device, device, "wgpuDeviceHasFeature");
    return @intFromBool(if (adapter_mod.featureFromName(feature)) |f| d.features.contains(f) else false);
}

/// Retires finished submissions and fires this device's ready callbacks, waiting for the queue to drain if `wait`. Returns
/// whether nothing is outstanding. A submission index is not supported (wgz passes none).
pub export fn wgpuDevicePoll(device: ?*c.struct_WGPUDeviceImpl, wait: u32, submission_index: [*c]const u64) callconv(.c) u32 {
    const d = object.cast(Device, device, "wgpuDevicePoll");
    if (object.checked and submission_index != null) @panic("wgz port: wgpuDevicePoll does not take a submission index");
    return @intFromBool(d.poll(wait != 0));
}

/// Drops a reference to the device.
pub export fn wgpuDeviceRelease(device: ?*c.struct_WGPUDeviceImpl) callconv(.c) void {
    object.cast(Device, device, "wgpuDeviceRelease").releasePublic();
}

/// Makes a surface for the Win32, Android or xcb window the descriptor's chain names; null when it cannot (no such source, or Vulkan
/// refuses).
pub export fn wgpuInstanceCreateSurface(instance: ?*c.struct_WGPUInstanceImpl, descriptor: [*c]const c.struct_WGPUSurfaceDescriptor) callconv(.c) ?*c.struct_WGPUSurfaceImpl {
    const i = object.cast(Instance, instance, "wgpuInstanceCreateSurface");
    const d: ?*const c.struct_WGPUSurfaceDescriptor = descriptor;
    return object.handleOf(?*c.struct_WGPUSurfaceImpl, Surface.create(i, d));
}

/// Retires every device's finished submissions and fires every ready callback.
pub export fn wgpuInstanceProcessEvents(instance: ?*c.struct_WGPUInstanceImpl) callconv(.c) void {
    object.cast(Instance, instance, "wgpuInstanceProcessEvents").processEvents();
}

/// Drops a public reference to the instance; the last one cancels the callbacks still queued.
pub export fn wgpuInstanceRelease(instance: ?*c.struct_WGPUInstanceImpl) callconv(.c) void {
    object.cast(Instance, instance, "wgpuInstanceRelease").releasePublic();
}

/// Chooses an adapter now and delivers the answer per the callback mode (`Unavailable` when nothing fits).
pub export fn wgpuInstanceRequestAdapter(instance: ?*c.struct_WGPUInstanceImpl, options: [*c]const c.struct_WGPURequestAdapterOptions, callback: c.struct_WGPURequestAdapterCallbackInfo) callconv(.c) c.struct_WGPUFuture {
    const i = object.cast(Instance, instance, "wgpuInstanceRequestAdapter");
    const o: ?*const c.struct_WGPURequestAdapterOptions = options;
    return i.requestAdapter(o, callback);
}

/// Drops a reference to the pipeline layout.
pub export fn wgpuPipelineLayoutRelease(layout: ?*c.struct_WGPUPipelineLayoutImpl) callconv(.c) void {
    object.release(object.cast(PipelineLayout, layout, "wgpuPipelineLayoutRelease"));
}

/// Marks the set destroyed; its pool is freed once the GPU is done with it.
pub export fn wgpuQuerySetDestroy(query_set: ?*c.struct_WGPUQuerySetImpl) callconv(.c) void {
    object.cast(QuerySet, query_set, "wgpuQuerySetDestroy").destroyNow();
}

/// The number of queries the set was made with.
pub export fn wgpuQuerySetGetCount(query_set: ?*c.struct_WGPUQuerySetImpl) callconv(.c) u32 {
    return object.cast(QuerySet, query_set, "wgpuQuerySetGetCount").count;
}

/// Drops a reference to the set.
pub export fn wgpuQuerySetRelease(query_set: ?*c.struct_WGPUQuerySetImpl) callconv(.c) void {
    object.release(object.cast(QuerySet, query_set, "wgpuQuerySetRelease"));
}

/// Nanoseconds per timestamp tick.
pub export fn wgpuQueueGetTimestampPeriod(queue: ?*c.struct_WGPUQueueImpl) callconv(.c) f32 {
    return object.cast(Queue, queue, "wgpuQueueGetTimestampPeriod").timestampPeriod();
}

/// Drops the device reference `wgpuDeviceGetQueue` took.
pub export fn wgpuQueueRelease(queue: ?*c.struct_WGPUQueueImpl) callconv(.c) void {
    object.cast(Queue, queue, "wgpuQueueRelease").device().releasePublic();
}

/// Submits finished command buffers, together with the pending writes.
pub export fn wgpuQueueSubmit(queue: ?*c.struct_WGPUQueueImpl, count: usize, commands: [*c]const ?*c.struct_WGPUCommandBufferImpl) callconv(.c) void {
    const d = object.cast(Queue, queue, "wgpuQueueSubmit").device();
    var stack: [16]*CommandBuffer = undefined;
    var heap: ?[]*CommandBuffer = null;
    defer if (heap) |h| d.gpa().free(h);
    const list: []*CommandBuffer = if (count <= stack.len) stack[0..count] else blk: {
        heap = d.gpa().alloc(*CommandBuffer, count) catch return d.fail(.out_of_memory, "wgpuQueueSubmit", "out of memory", .{});
        break :blk heap.?;
    };
    for (list, 0..) |*slot, i| slot.* = object.cast(CommandBuffer, commands[i], "wgpuQueueSubmit");
    queue_mod.submit(d, list);
}

/// Copies `data` into the buffer through a staging buffer, ordered with the submissions around it.
pub export fn wgpuQueueWriteBuffer(queue: ?*c.struct_WGPUQueueImpl, buffer: ?*c.struct_WGPUBufferImpl, offset: u64, data: ?*const anyopaque, size: usize) callconv(.c) void {
    const bytes: []const u8 = if (size == 0) &.{} else @as([*]const u8, @ptrCast(data.?))[0..size];
    queue_mod.writeBuffer(object.cast(Queue, queue, "wgpuQueueWriteBuffer").device(), object.cast(Buffer, buffer, "wgpuQueueWriteBuffer"), offset, bytes);
}

/// Copies `data` into a texture region through a staging buffer, repacking its rows, ordered with the submissions around it.
pub export fn wgpuQueueWriteTexture(queue: ?*c.struct_WGPUQueueImpl, destination: [*c]const c.struct_WGPUTexelCopyTextureInfo, data: ?*const anyopaque, data_size: usize, data_layout: [*c]const c.struct_WGPUTexelCopyBufferLayout, write_size: [*c]const c.struct_WGPUExtent3D) callconv(.c) void {
    const bytes: []const u8 = if (data_size == 0) &.{} else @as([*]const u8, @ptrCast(data.?))[0..data_size];
    queue_mod.writeTexture(object.cast(Queue, queue, "wgpuQueueWriteTexture").device(), textureSide(destination, "wgpuQueueWriteTexture"), bytes, layoutOf(data_layout.*), extentOf(write_size));
}

/// Draws `vertex_count` vertices of `instance_count` instances with the pipeline set.
pub export fn wgpuRenderPassEncoderDraw(pass: ?*c.struct_WGPURenderPassEncoderImpl, vertex_count: u32, instance_count: u32, first_vertex: u32, first_instance: u32) callconv(.c) void {
    object.cast(RenderPassEncoder, pass, "wgpuRenderPassEncoderDraw").draw(vertex_count, instance_count, first_vertex, first_instance);
}

/// Draws `index_count` indices of `instance_count` instances with the pipeline and index buffer set.
pub export fn wgpuRenderPassEncoderDrawIndexed(pass: ?*c.struct_WGPURenderPassEncoderImpl, index_count: u32, instance_count: u32, first_index: u32, base_vertex: i32, first_instance: u32) callconv(.c) void {
    object.cast(RenderPassEncoder, pass, "wgpuRenderPassEncoderDrawIndexed").drawIndexed(index_count, instance_count, first_index, base_vertex, first_instance);
}

/// Records a draw whose arguments the GPU reads from `indirect_buffer` at `indirect_offset` (four 32-bit words).
pub export fn wgpuRenderPassEncoderDrawIndirect(pass: ?*c.struct_WGPURenderPassEncoderImpl, indirect_buffer: ?*c.struct_WGPUBufferImpl, indirect_offset: u64) callconv(.c) void {
    const op = "wgpuRenderPassEncoderDrawIndirect";
    object.cast(RenderPassEncoder, pass, op).drawIndirect(object.cast(Buffer, indirect_buffer, op), indirect_offset);
}

/// Records an indexed draw whose arguments the GPU reads from `indirect_buffer` at `indirect_offset` (five 32-bit words).
pub export fn wgpuRenderPassEncoderDrawIndexedIndirect(pass: ?*c.struct_WGPURenderPassEncoderImpl, indirect_buffer: ?*c.struct_WGPUBufferImpl, indirect_offset: u64) callconv(.c) void {
    const op = "wgpuRenderPassEncoderDrawIndexedIndirect";
    object.cast(RenderPassEncoder, pass, op).drawIndexedIndirect(object.cast(Buffer, indirect_buffer, op), indirect_offset);
}

/// Starts occlusion query `query_index` of the pass's occlusion query set: it counts the samples of the draws until
/// `wgpuRenderPassEncoderEndOcclusionQuery` that pass the depth and stencil tests (zero or not is all WebGPU promises).
pub export fn wgpuRenderPassEncoderBeginOcclusionQuery(pass: ?*c.struct_WGPURenderPassEncoderImpl, query_index: u32) callconv(.c) void {
    object.cast(RenderPassEncoder, pass, "wgpuRenderPassEncoderBeginOcclusionQuery").beginOcclusionQuery(query_index);
}

/// Ends the pass's open occlusion query.
pub export fn wgpuRenderPassEncoderEndOcclusionQuery(pass: ?*c.struct_WGPURenderPassEncoderImpl) callconv(.c) void {
    object.cast(RenderPassEncoder, pass, "wgpuRenderPassEncoderEndOcclusionQuery").endOcclusionQuery();
}

/// Ends the pass, which unlocks its encoder.
pub export fn wgpuRenderPassEncoderEnd(pass: ?*c.struct_WGPURenderPassEncoderImpl) callconv(.c) void {
    object.cast(RenderPassEncoder, pass, "wgpuRenderPassEncoderEnd").end();
}

/// Closes the innermost debug group of the pass.
pub export fn wgpuRenderPassEncoderPopDebugGroup(pass: ?*c.struct_WGPURenderPassEncoderImpl) callconv(.c) void {
    object.cast(RenderPassEncoder, pass, "wgpuRenderPassEncoderPopDebugGroup").popDebugGroup();
}

/// Opens a debug group in the pass (capture tools show it; without `VK_EXT_debug_utils` it only has to balance).
pub export fn wgpuRenderPassEncoderPushDebugGroup(pass: ?*c.struct_WGPURenderPassEncoderImpl, label: c.struct_WGPUStringView) callconv(.c) void {
    object.cast(RenderPassEncoder, pass, "wgpuRenderPassEncoderPushDebugGroup").pushDebugGroup(shader_mod.viewText(label));
}

/// Drops a reference to the pass; one released without ending leaves its encoder failed.
pub export fn wgpuRenderPassEncoderRelease(pass: ?*c.struct_WGPURenderPassEncoderImpl) callconv(.c) void {
    object.release(object.cast(RenderPassEncoder, pass, "wgpuRenderPassEncoderRelease"));
}

/// Binds a group at `index` for the draws that follow. Dynamic offsets are not supported yet.
pub export fn wgpuRenderPassEncoderSetBindGroup(pass: ?*c.struct_WGPURenderPassEncoderImpl, index: u32, group: ?*c.struct_WGPUBindGroupImpl, offset_count: usize, _: [*c]const u32) callconv(.c) void {
    object.cast(RenderPassEncoder, pass, "wgpuRenderPassEncoderSetBindGroup").setBindGroup(index, object.cast(BindGroup, group, "wgpuRenderPassEncoderSetBindGroup"), offset_count);
}

/// Binds an index buffer range for the indexed draws that follow.
pub export fn wgpuRenderPassEncoderSetIndexBuffer(pass: ?*c.struct_WGPURenderPassEncoderImpl, buffer: ?*c.struct_WGPUBufferImpl, index_format: c_uint, offset: u64, size: u64) callconv(.c) void {
    object.cast(RenderPassEncoder, pass, "wgpuRenderPassEncoderSetIndexBuffer").setIndexBuffer(object.cast(Buffer, buffer, "wgpuRenderPassEncoderSetIndexBuffer"), index_format, offset, size);
}

/// Selects the pipeline for the draws that follow.
pub export fn wgpuRenderPassEncoderSetImmediates(pass: ?*c.struct_WGPURenderPassEncoderImpl, offset: u32, data: ?*const anyopaque, size: usize) callconv(.c) void {
    object.cast(RenderPassEncoder, pass, "wgpuRenderPassEncoderSetImmediates").setImmediates(offset, data, size);
}

pub export fn wgpuRenderPassEncoderSetPipeline(pass: ?*c.struct_WGPURenderPassEncoderImpl, pipeline: ?*c.struct_WGPURenderPipelineImpl) callconv(.c) void {
    object.cast(RenderPassEncoder, pass, "wgpuRenderPassEncoderSetPipeline").setPipeline(object.cast(RenderPipeline, pipeline, "wgpuRenderPassEncoderSetPipeline"));
}

/// Sets the scissor rectangle.
pub export fn wgpuRenderPassEncoderSetScissorRect(pass: ?*c.struct_WGPURenderPassEncoderImpl, x: u32, y: u32, width: u32, height: u32) callconv(.c) void {
    object.cast(RenderPassEncoder, pass, "wgpuRenderPassEncoderSetScissorRect").setScissorRect(x, y, width, height);
}

/// Sets the stencil reference value of the draws that follow.
pub export fn wgpuRenderPassEncoderSetStencilReference(pass: ?*c.struct_WGPURenderPassEncoderImpl, reference: u32) callconv(.c) void {
    object.cast(RenderPassEncoder, pass, "wgpuRenderPassEncoderSetStencilReference").setStencilReference(reference);
}

/// Binds a vertex buffer range to `slot`; a null buffer unbinds it.
pub export fn wgpuRenderPassEncoderSetVertexBuffer(pass: ?*c.struct_WGPURenderPassEncoderImpl, slot: u32, buffer: ?*c.struct_WGPUBufferImpl, offset: u64, size: u64) callconv(.c) void {
    const b: ?*Buffer = if (buffer == null) null else object.cast(Buffer, buffer, "wgpuRenderPassEncoderSetVertexBuffer");
    object.cast(RenderPassEncoder, pass, "wgpuRenderPassEncoderSetVertexBuffer").setVertexBuffer(slot, b, offset, size);
}

/// Sets the viewport.
pub export fn wgpuRenderPassEncoderSetViewport(pass: ?*c.struct_WGPURenderPassEncoderImpl, x: f32, y: f32, width: f32, height: f32, min_depth: f32, max_depth: f32) callconv(.c) void {
    object.cast(RenderPassEncoder, pass, "wgpuRenderPassEncoderSetViewport").setViewport(x, y, width, height, min_depth, max_depth);
}

/// A new reference to the bind group layout of group `index`; an index out of range gives an invalid layout after an error.
pub export fn wgpuRenderPipelineGetBindGroupLayout(pipeline: ?*c.struct_WGPURenderPipelineImpl, index: u32) callconv(.c) ?*c.struct_WGPUBindGroupLayoutImpl {
    const l = object.cast(RenderPipeline, pipeline, "wgpuRenderPipelineGetBindGroupLayout").bindGroupLayout(index) catch return null;
    return object.handleOf(?*c.struct_WGPUBindGroupLayoutImpl, l);
}

/// Drops a reference to the pipeline.
pub export fn wgpuRenderPipelineRelease(pipeline: ?*c.struct_WGPURenderPipelineImpl) callconv(.c) void {
    object.release(object.cast(RenderPipeline, pipeline, "wgpuRenderPipelineRelease"));
}

/// Drops a reference to the sampler.
pub export fn wgpuSamplerRelease(sampler: ?*c.struct_WGPUSamplerImpl) callconv(.c) void {
    object.release(object.cast(Sampler, sampler, "wgpuSamplerRelease"));
}

/// Drops a reference to the shader module.
pub export fn wgpuShaderModuleRelease(module: ?*c.struct_WGPUShaderModuleImpl) callconv(.c) void {
    object.release(object.cast(ShaderModule, module, "wgpuShaderModuleRelease"));
}

/// Frees the arrays `wgpuSurfaceGetCapabilities` allocated.
pub export fn wgpuSurfaceCapabilitiesFreeMembers(capabilities: c.struct_WGPUSurfaceCapabilities) callconv(.c) void {
    surface_mod.freeCapabilities(info_allocator, capabilities);
}

/// Replaces the surface's swapchain; a bad request is an uncaptured error of the device.
pub export fn wgpuSurfaceConfigure(surface: ?*c.struct_WGPUSurfaceImpl, config: [*c]const c.struct_WGPUSurfaceConfiguration) callconv(.c) void {
    object.cast(Surface, surface, "wgpuSurfaceConfigure").configure(config);
}

/// What the surface offers the adapter.
pub export fn wgpuSurfaceGetCapabilities(surface: ?*c.struct_WGPUSurfaceImpl, adapter: ?*c.struct_WGPUAdapterImpl, capabilities: [*c]c.struct_WGPUSurfaceCapabilities) callconv(.c) c_uint {
    return object.cast(Surface, surface, "wgpuSurfaceGetCapabilities").capabilities(object.cast(Adapter, adapter, "wgpuSurfaceGetCapabilities"), info_allocator, capabilities);
}

/// Acquires the surface's current texture (the caller owns a reference to it) or says why not.
pub export fn wgpuSurfaceGetCurrentTexture(surface: ?*c.struct_WGPUSurfaceImpl, surface_texture: [*c]c.struct_WGPUSurfaceTexture) callconv(.c) void {
    const got = object.cast(Surface, surface, "wgpuSurfaceGetCurrentTexture").acquire();
    surface_texture.*.status = got.status;
    surface_texture.*.texture = object.handleOf(?*c.struct_WGPUTextureImpl, got.texture);
}

/// Presents the current texture.
pub export fn wgpuSurfacePresent(surface: ?*c.struct_WGPUSurfaceImpl) callconv(.c) c_uint {
    return object.cast(Surface, surface, "wgpuSurfacePresent").present();
}

/// Drops a reference to the surface.
pub export fn wgpuSurfaceRelease(surface: ?*c.struct_WGPUSurfaceImpl) callconv(.c) void {
    object.release(object.cast(Surface, surface, "wgpuSurfaceRelease"));
}

/// Drops the surface's swapchain.
pub export fn wgpuSurfaceUnconfigure(surface: ?*c.struct_WGPUSurfaceImpl) callconv(.c) void {
    object.cast(Surface, surface, "wgpuSurfaceUnconfigure").unconfigure();
}

/// Creates a view (a null descriptor means the defaults: the whole texture). A bad view is an invalid object after an error.
pub export fn wgpuTextureCreateView(texture: ?*c.struct_WGPUTextureImpl, descriptor: [*c]const c.struct_WGPUTextureViewDescriptor) callconv(.c) ?*c.struct_WGPUTextureViewImpl {
    const t = object.cast(Texture, texture, "wgpuTextureCreateView");
    const d: ?*const c.struct_WGPUTextureViewDescriptor = descriptor;
    const v = t.createView(d) catch return null;
    return object.handleOf(?*c.struct_WGPUTextureViewImpl, v);
}

/// Marks the texture destroyed; its image is freed once the GPU is done with it.
pub export fn wgpuTextureDestroy(texture: ?*c.struct_WGPUTextureImpl) callconv(.c) void {
    object.cast(Texture, texture, "wgpuTextureDestroy").destroyNow();
}

/// The format the texture was created with (also for an invalid texture).
pub export fn wgpuTextureGetFormat(texture: ?*c.struct_WGPUTextureImpl) callconv(.c) c_uint {
    return object.cast(Texture, texture, "wgpuTextureGetFormat").info.format;
}

/// The height the texture was created with (also for an invalid texture).
pub export fn wgpuTextureGetHeight(texture: ?*c.struct_WGPUTextureImpl) callconv(.c) u32 {
    return object.cast(Texture, texture, "wgpuTextureGetHeight").info.height;
}

/// The width the texture was created with (also for an invalid texture).
pub export fn wgpuTextureGetWidth(texture: ?*c.struct_WGPUTextureImpl) callconv(.c) u32 {
    return object.cast(Texture, texture, "wgpuTextureGetWidth").info.width;
}

/// Drops a reference to the texture.
pub export fn wgpuTextureRelease(texture: ?*c.struct_WGPUTextureImpl) callconv(.c) void {
    object.release(object.cast(Texture, texture, "wgpuTextureRelease"));
}

/// Drops a reference to the view.
pub export fn wgpuTextureViewRelease(view: ?*c.struct_WGPUTextureViewImpl) callconv(.c) void {
    object.release(object.cast(TextureView, view, "wgpuTextureViewRelease"));
}
