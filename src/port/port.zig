//! Zig implementation of webgpu.h, imported by wgz in place of libwgpu_native.a by `-Dgpu-impl=port`. Instance, adapter, device
//! and queue, buffers, copies and submission run on Vulkan (`docs/design/vulkan-backend.md`); every other function is still a stub that panics naming itself,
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

const Buffer = buffer_mod.Buffer;
const CommandEncoder = encoder_mod.CommandEncoder;
const CommandBuffer = encoder_mod.CommandBuffer;
const Instance = instance_mod.Instance;
const Adapter = adapter_mod.Adapter;
const Device = device_mod.Device;
const Queue = device_mod.Queue;

/// Allocates the strings of `wgpuAdapterGetInfo`, which `wgpuAdapterInfoFreeMembers` frees without any handle to find an allocator by.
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
    _ = @import("vk.zig");
    _ = @import("object.zig");
    _ = @import("errors.zig");
    _ = @import("events.zig");
    _ = @import("adapter.zig");
    _ = @import("alloc.zig");
    _ = @import("state.zig");
    _ = @import("buffer.zig");
    _ = @import("encoder.zig");
    _ = @import("queue.zig");
    _ = @import("driver_tests.zig");
    _ = @import("buffer_tests.zig");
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
    info.* = adapter_mod.fillInfo(info_allocator, &a.desc) catch return c.WGPUStatus_Error;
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

/// Stub: panics.
pub export fn wgpuBindGroupLayoutRelease(_: ?*c.struct_WGPUBindGroupLayoutImpl) callconv(.c) void {
    notImplemented("wgpuBindGroupLayoutRelease");
}

/// Stub: panics.
pub export fn wgpuBindGroupRelease(_: ?*c.struct_WGPUBindGroupImpl) callconv(.c) void {
    notImplemented("wgpuBindGroupRelease");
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

/// Stub: panics.
pub export fn wgpuCommandEncoderBeginComputePass(_: ?*c.struct_WGPUCommandEncoderImpl, _: [*c]const c.struct_WGPUComputePassDescriptor) callconv(.c) ?*c.struct_WGPUComputePassEncoderImpl {
    notImplemented("wgpuCommandEncoderBeginComputePass");
}

/// Stub: panics.
pub export fn wgpuCommandEncoderBeginRenderPass(_: ?*c.struct_WGPUCommandEncoderImpl, _: [*c]const c.struct_WGPURenderPassDescriptor) callconv(.c) ?*c.struct_WGPURenderPassEncoderImpl {
    notImplemented("wgpuCommandEncoderBeginRenderPass");
}

/// Records a buffer-to-buffer copy.
pub export fn wgpuCommandEncoderCopyBufferToBuffer(encoder: ?*c.struct_WGPUCommandEncoderImpl, source: ?*c.struct_WGPUBufferImpl, source_offset: u64, destination: ?*c.struct_WGPUBufferImpl, destination_offset: u64, size: u64) callconv(.c) void {
    const e = object.cast(CommandEncoder, encoder, "wgpuCommandEncoderCopyBufferToBuffer");
    e.copyBufferToBuffer(object.cast(Buffer, source, "wgpuCommandEncoderCopyBufferToBuffer"), source_offset, object.cast(Buffer, destination, "wgpuCommandEncoderCopyBufferToBuffer"), destination_offset, size);
}

/// Stub: panics.
pub export fn wgpuCommandEncoderCopyBufferToTexture(_: ?*c.struct_WGPUCommandEncoderImpl, _: [*c]const c.struct_WGPUTexelCopyBufferInfo, _: [*c]const c.struct_WGPUTexelCopyTextureInfo, _: [*c]const c.struct_WGPUExtent3D) callconv(.c) void {
    notImplemented("wgpuCommandEncoderCopyBufferToTexture");
}

/// Stub: panics.
pub export fn wgpuCommandEncoderCopyTextureToBuffer(_: ?*c.struct_WGPUCommandEncoderImpl, _: [*c]const c.struct_WGPUTexelCopyTextureInfo, _: [*c]const c.struct_WGPUTexelCopyBufferInfo, _: [*c]const c.struct_WGPUExtent3D) callconv(.c) void {
    notImplemented("wgpuCommandEncoderCopyTextureToBuffer");
}

/// Stub: panics.
pub export fn wgpuCommandEncoderCopyTextureToTexture(_: ?*c.struct_WGPUCommandEncoderImpl, _: [*c]const c.struct_WGPUTexelCopyTextureInfo, _: [*c]const c.struct_WGPUTexelCopyTextureInfo, _: [*c]const c.struct_WGPUExtent3D) callconv(.c) void {
    notImplemented("wgpuCommandEncoderCopyTextureToTexture");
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

/// Stub: panics.
pub export fn wgpuCommandEncoderResolveQuerySet(_: ?*c.struct_WGPUCommandEncoderImpl, _: ?*c.struct_WGPUQuerySetImpl, _: u32, _: u32, _: ?*c.struct_WGPUBufferImpl, _: u64) callconv(.c) void {
    notImplemented("wgpuCommandEncoderResolveQuerySet");
}

/// Stub: panics.
pub export fn wgpuComputePassEncoderDispatchWorkgroups(_: ?*c.struct_WGPUComputePassEncoderImpl, _: u32, _: u32, _: u32) callconv(.c) void {
    notImplemented("wgpuComputePassEncoderDispatchWorkgroups");
}

/// Stub: panics.
pub export fn wgpuComputePassEncoderEnd(_: ?*c.struct_WGPUComputePassEncoderImpl) callconv(.c) void {
    notImplemented("wgpuComputePassEncoderEnd");
}

/// Stub: panics.
pub export fn wgpuComputePassEncoderRelease(_: ?*c.struct_WGPUComputePassEncoderImpl) callconv(.c) void {
    notImplemented("wgpuComputePassEncoderRelease");
}

/// Stub: panics.
pub export fn wgpuComputePassEncoderSetBindGroup(_: ?*c.struct_WGPUComputePassEncoderImpl, _: u32, _: ?*c.struct_WGPUBindGroupImpl, _: usize, _: [*c]const u32) callconv(.c) void {
    notImplemented("wgpuComputePassEncoderSetBindGroup");
}

/// Stub: panics.
pub export fn wgpuComputePassEncoderSetPipeline(_: ?*c.struct_WGPUComputePassEncoderImpl, _: ?*c.struct_WGPUComputePipelineImpl) callconv(.c) void {
    notImplemented("wgpuComputePassEncoderSetPipeline");
}

/// Stub: panics.
pub export fn wgpuComputePipelineGetBindGroupLayout(_: ?*c.struct_WGPUComputePipelineImpl, _: u32) callconv(.c) ?*c.struct_WGPUBindGroupLayoutImpl {
    notImplemented("wgpuComputePipelineGetBindGroupLayout");
}

/// Stub: panics.
pub export fn wgpuComputePipelineRelease(_: ?*c.struct_WGPUComputePipelineImpl) callconv(.c) void {
    notImplemented("wgpuComputePipelineRelease");
}

/// Creates an instance. A machine without Vulkan still gets one; its adapter requests answer `Unavailable`.
pub export fn wgpuCreateInstance(_: [*c]const c.struct_WGPUInstanceDescriptor) callconv(.c) ?*c.struct_WGPUInstanceImpl {
    const inst = instance_mod.createSystem() catch return null;
    return object.handleOf(?*c.struct_WGPUInstanceImpl, inst);
}

/// Stub: panics.
pub export fn wgpuDeviceCreateBindGroup(_: ?*c.struct_WGPUDeviceImpl, _: [*c]const c.struct_WGPUBindGroupDescriptor) callconv(.c) ?*c.struct_WGPUBindGroupImpl {
    notImplemented("wgpuDeviceCreateBindGroup");
}

/// Stub: panics.
pub export fn wgpuDeviceCreateBindGroupLayout(_: ?*c.struct_WGPUDeviceImpl, _: [*c]const c.struct_WGPUBindGroupLayoutDescriptor) callconv(.c) ?*c.struct_WGPUBindGroupLayoutImpl {
    notImplemented("wgpuDeviceCreateBindGroupLayout");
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

/// Stub: panics.
pub export fn wgpuDeviceCreateComputePipeline(_: ?*c.struct_WGPUDeviceImpl, _: [*c]const c.struct_WGPUComputePipelineDescriptor) callconv(.c) ?*c.struct_WGPUComputePipelineImpl {
    notImplemented("wgpuDeviceCreateComputePipeline");
}

/// Stub: panics.
pub export fn wgpuDeviceCreatePipelineLayout(_: ?*c.struct_WGPUDeviceImpl, _: [*c]const c.struct_WGPUPipelineLayoutDescriptor) callconv(.c) ?*c.struct_WGPUPipelineLayoutImpl {
    notImplemented("wgpuDeviceCreatePipelineLayout");
}

/// Stub: panics.
pub export fn wgpuDeviceCreateQuerySet(_: ?*c.struct_WGPUDeviceImpl, _: [*c]const c.struct_WGPUQuerySetDescriptor) callconv(.c) ?*c.struct_WGPUQuerySetImpl {
    notImplemented("wgpuDeviceCreateQuerySet");
}

/// Stub: panics.
pub export fn wgpuDeviceCreateRenderPipeline(_: ?*c.struct_WGPUDeviceImpl, _: [*c]const c.struct_WGPURenderPipelineDescriptor) callconv(.c) ?*c.struct_WGPURenderPipelineImpl {
    notImplemented("wgpuDeviceCreateRenderPipeline");
}

/// Stub: panics.
pub export fn wgpuDeviceCreateSampler(_: ?*c.struct_WGPUDeviceImpl, _: [*c]const c.struct_WGPUSamplerDescriptor) callconv(.c) ?*c.struct_WGPUSamplerImpl {
    notImplemented("wgpuDeviceCreateSampler");
}

/// Stub: panics.
pub export fn wgpuDeviceCreateShaderModule(_: ?*c.struct_WGPUDeviceImpl, _: [*c]const c.struct_WGPUShaderModuleDescriptor) callconv(.c) ?*c.struct_WGPUShaderModuleImpl {
    notImplemented("wgpuDeviceCreateShaderModule");
}

/// Stub: panics.
pub export fn wgpuDeviceCreateTexture(_: ?*c.struct_WGPUDeviceImpl, _: [*c]const c.struct_WGPUTextureDescriptor) callconv(.c) ?*c.struct_WGPUTextureImpl {
    notImplemented("wgpuDeviceCreateTexture");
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

/// Stub: panics.
pub export fn wgpuInstanceCreateSurface(_: ?*c.struct_WGPUInstanceImpl, _: [*c]const c.struct_WGPUSurfaceDescriptor) callconv(.c) ?*c.struct_WGPUSurfaceImpl {
    notImplemented("wgpuInstanceCreateSurface");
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

/// Stub: panics.
pub export fn wgpuPipelineLayoutRelease(_: ?*c.struct_WGPUPipelineLayoutImpl) callconv(.c) void {
    notImplemented("wgpuPipelineLayoutRelease");
}

/// Stub: panics.
pub export fn wgpuQuerySetDestroy(_: ?*c.struct_WGPUQuerySetImpl) callconv(.c) void {
    notImplemented("wgpuQuerySetDestroy");
}

/// Stub: panics.
pub export fn wgpuQuerySetGetCount(_: ?*c.struct_WGPUQuerySetImpl) callconv(.c) u32 {
    notImplemented("wgpuQuerySetGetCount");
}

/// Stub: panics.
pub export fn wgpuQuerySetRelease(_: ?*c.struct_WGPUQuerySetImpl) callconv(.c) void {
    notImplemented("wgpuQuerySetRelease");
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

/// Stub: panics.
pub export fn wgpuQueueWriteTexture(_: ?*c.struct_WGPUQueueImpl, _: [*c]const c.struct_WGPUTexelCopyTextureInfo, _: ?*const anyopaque, _: usize, _: [*c]const c.struct_WGPUTexelCopyBufferLayout, _: [*c]const c.struct_WGPUExtent3D) callconv(.c) void {
    notImplemented("wgpuQueueWriteTexture");
}

/// Stub: panics.
pub export fn wgpuRenderPassEncoderDraw(_: ?*c.struct_WGPURenderPassEncoderImpl, _: u32, _: u32, _: u32, _: u32) callconv(.c) void {
    notImplemented("wgpuRenderPassEncoderDraw");
}

/// Stub: panics.
pub export fn wgpuRenderPassEncoderDrawIndexed(_: ?*c.struct_WGPURenderPassEncoderImpl, _: u32, _: u32, _: u32, _: i32, _: u32) callconv(.c) void {
    notImplemented("wgpuRenderPassEncoderDrawIndexed");
}

/// Stub: panics.
pub export fn wgpuRenderPassEncoderEnd(_: ?*c.struct_WGPURenderPassEncoderImpl) callconv(.c) void {
    notImplemented("wgpuRenderPassEncoderEnd");
}

/// Stub: panics.
pub export fn wgpuRenderPassEncoderPopDebugGroup(_: ?*c.struct_WGPURenderPassEncoderImpl) callconv(.c) void {
    notImplemented("wgpuRenderPassEncoderPopDebugGroup");
}

/// Stub: panics.
pub export fn wgpuRenderPassEncoderPushDebugGroup(_: ?*c.struct_WGPURenderPassEncoderImpl, _: c.struct_WGPUStringView) callconv(.c) void {
    notImplemented("wgpuRenderPassEncoderPushDebugGroup");
}

/// Stub: panics.
pub export fn wgpuRenderPassEncoderRelease(_: ?*c.struct_WGPURenderPassEncoderImpl) callconv(.c) void {
    notImplemented("wgpuRenderPassEncoderRelease");
}

/// Stub: panics.
pub export fn wgpuRenderPassEncoderSetBindGroup(_: ?*c.struct_WGPURenderPassEncoderImpl, _: u32, _: ?*c.struct_WGPUBindGroupImpl, _: usize, _: [*c]const u32) callconv(.c) void {
    notImplemented("wgpuRenderPassEncoderSetBindGroup");
}

/// Stub: panics.
pub export fn wgpuRenderPassEncoderSetIndexBuffer(_: ?*c.struct_WGPURenderPassEncoderImpl, _: ?*c.struct_WGPUBufferImpl, _: c_uint, _: u64, _: u64) callconv(.c) void {
    notImplemented("wgpuRenderPassEncoderSetIndexBuffer");
}

/// Stub: panics.
pub export fn wgpuRenderPassEncoderSetPipeline(_: ?*c.struct_WGPURenderPassEncoderImpl, _: ?*c.struct_WGPURenderPipelineImpl) callconv(.c) void {
    notImplemented("wgpuRenderPassEncoderSetPipeline");
}

/// Stub: panics.
pub export fn wgpuRenderPassEncoderSetScissorRect(_: ?*c.struct_WGPURenderPassEncoderImpl, _: u32, _: u32, _: u32, _: u32) callconv(.c) void {
    notImplemented("wgpuRenderPassEncoderSetScissorRect");
}

/// Stub: panics.
pub export fn wgpuRenderPassEncoderSetStencilReference(_: ?*c.struct_WGPURenderPassEncoderImpl, _: u32) callconv(.c) void {
    notImplemented("wgpuRenderPassEncoderSetStencilReference");
}

/// Stub: panics.
pub export fn wgpuRenderPassEncoderSetVertexBuffer(_: ?*c.struct_WGPURenderPassEncoderImpl, _: u32, _: ?*c.struct_WGPUBufferImpl, _: u64, _: u64) callconv(.c) void {
    notImplemented("wgpuRenderPassEncoderSetVertexBuffer");
}

/// Stub: panics.
pub export fn wgpuRenderPassEncoderSetViewport(_: ?*c.struct_WGPURenderPassEncoderImpl, _: f32, _: f32, _: f32, _: f32, _: f32, _: f32) callconv(.c) void {
    notImplemented("wgpuRenderPassEncoderSetViewport");
}

/// Stub: panics.
pub export fn wgpuRenderPipelineGetBindGroupLayout(_: ?*c.struct_WGPURenderPipelineImpl, _: u32) callconv(.c) ?*c.struct_WGPUBindGroupLayoutImpl {
    notImplemented("wgpuRenderPipelineGetBindGroupLayout");
}

/// Stub: panics.
pub export fn wgpuRenderPipelineRelease(_: ?*c.struct_WGPURenderPipelineImpl) callconv(.c) void {
    notImplemented("wgpuRenderPipelineRelease");
}

/// Stub: panics.
pub export fn wgpuSamplerRelease(_: ?*c.struct_WGPUSamplerImpl) callconv(.c) void {
    notImplemented("wgpuSamplerRelease");
}

/// Stub: panics.
pub export fn wgpuShaderModuleRelease(_: ?*c.struct_WGPUShaderModuleImpl) callconv(.c) void {
    notImplemented("wgpuShaderModuleRelease");
}

/// Stub: panics.
pub export fn wgpuSurfaceCapabilitiesFreeMembers(_: c.struct_WGPUSurfaceCapabilities) callconv(.c) void {
    notImplemented("wgpuSurfaceCapabilitiesFreeMembers");
}

/// Stub: panics.
pub export fn wgpuSurfaceConfigure(_: ?*c.struct_WGPUSurfaceImpl, _: [*c]const c.struct_WGPUSurfaceConfiguration) callconv(.c) void {
    notImplemented("wgpuSurfaceConfigure");
}

/// Stub: panics.
pub export fn wgpuSurfaceGetCapabilities(_: ?*c.struct_WGPUSurfaceImpl, _: ?*c.struct_WGPUAdapterImpl, _: [*c]c.struct_WGPUSurfaceCapabilities) callconv(.c) c_uint {
    notImplemented("wgpuSurfaceGetCapabilities");
}

/// Stub: panics.
pub export fn wgpuSurfaceGetCurrentTexture(_: ?*c.struct_WGPUSurfaceImpl, _: [*c]c.struct_WGPUSurfaceTexture) callconv(.c) void {
    notImplemented("wgpuSurfaceGetCurrentTexture");
}

/// Stub: panics.
pub export fn wgpuSurfacePresent(_: ?*c.struct_WGPUSurfaceImpl) callconv(.c) c_uint {
    notImplemented("wgpuSurfacePresent");
}

/// Stub: panics.
pub export fn wgpuSurfaceRelease(_: ?*c.struct_WGPUSurfaceImpl) callconv(.c) void {
    notImplemented("wgpuSurfaceRelease");
}

/// Stub: panics.
pub export fn wgpuSurfaceUnconfigure(_: ?*c.struct_WGPUSurfaceImpl) callconv(.c) void {
    notImplemented("wgpuSurfaceUnconfigure");
}

/// Stub: panics.
pub export fn wgpuTextureCreateView(_: ?*c.struct_WGPUTextureImpl, _: [*c]const c.struct_WGPUTextureViewDescriptor) callconv(.c) ?*c.struct_WGPUTextureViewImpl {
    notImplemented("wgpuTextureCreateView");
}

/// Stub: panics.
pub export fn wgpuTextureDestroy(_: ?*c.struct_WGPUTextureImpl) callconv(.c) void {
    notImplemented("wgpuTextureDestroy");
}

/// Stub: panics.
pub export fn wgpuTextureGetFormat(_: ?*c.struct_WGPUTextureImpl) callconv(.c) c_uint {
    notImplemented("wgpuTextureGetFormat");
}

/// Stub: panics.
pub export fn wgpuTextureGetHeight(_: ?*c.struct_WGPUTextureImpl) callconv(.c) u32 {
    notImplemented("wgpuTextureGetHeight");
}

/// Stub: panics.
pub export fn wgpuTextureGetWidth(_: ?*c.struct_WGPUTextureImpl) callconv(.c) u32 {
    notImplemented("wgpuTextureGetWidth");
}

/// Stub: panics.
pub export fn wgpuTextureRelease(_: ?*c.struct_WGPUTextureImpl) callconv(.c) void {
    notImplemented("wgpuTextureRelease");
}

/// Stub: panics.
pub export fn wgpuTextureViewRelease(_: ?*c.struct_WGPUTextureViewImpl) callconv(.c) void {
    notImplemented("wgpuTextureViewRelease");
}
