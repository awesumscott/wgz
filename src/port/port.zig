//! Zig implementation of webgpu.h, linked in place of libwgpu_native.a by `-Dgpu-impl=port`. For now every function is a
//! stub that panics naming itself; a Vulkan backend replaces them one by one.
//!
//! The set of functions is every `wgpu*` symbol wgz calls on native targets (webgpu.h, plus the two wgpu-native extensions
//! `wgpuDevicePoll` and `wgpuQueueGetTimestampPeriod` from wgpu.h). Completeness is checked three ways:
//! a missing function is a link error in the port build; a function whose type differs from the translated header's is a
//! compile error (the comptime block below); and `tools/check_imports.zig --port` compares the `pub export fn` lines of this
//! file with the imports of the web-coverage wasm, the same list the JS shim is measured against.
//! Keep one `pub export fn wgpuName(` per function: that tool reads this file as text.
const std = @import("std");
const c = @import("c");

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

test "stub message names the function" {
    try std.testing.expectEqualStrings("wgz port: wgpuFoo not implemented", notImplementedMessage("wgpuFoo"));
}

test "every export is a stub the header declares" {
    inline for (@typeInfo(@This()).@"struct".decl_names) |d| {
        if (comptime std.mem.startsWith(u8, d, "wgpu")) try std.testing.expect(@hasDecl(c, d));
    }
}

/// Stub: panics.
pub export fn wgpuAdapterGetInfo(_: ?*c.struct_WGPUAdapterImpl, _: [*c]c.struct_WGPUAdapterInfo) callconv(.c) c_uint {
    notImplemented("wgpuAdapterGetInfo");
}

/// Stub: panics.
pub export fn wgpuAdapterGetLimits(_: ?*c.struct_WGPUAdapterImpl, _: [*c]c.struct_WGPULimits) callconv(.c) c_uint {
    notImplemented("wgpuAdapterGetLimits");
}

/// Stub: panics.
pub export fn wgpuAdapterHasFeature(_: ?*c.struct_WGPUAdapterImpl, _: c_uint) callconv(.c) u32 {
    notImplemented("wgpuAdapterHasFeature");
}

/// Stub: panics.
pub export fn wgpuAdapterInfoFreeMembers(_: c.struct_WGPUAdapterInfo) callconv(.c) void {
    notImplemented("wgpuAdapterInfoFreeMembers");
}

/// Stub: panics.
pub export fn wgpuAdapterRelease(_: ?*c.struct_WGPUAdapterImpl) callconv(.c) void {
    notImplemented("wgpuAdapterRelease");
}

/// Stub: panics.
pub export fn wgpuAdapterRequestDevice(_: ?*c.struct_WGPUAdapterImpl, _: [*c]const c.struct_WGPUDeviceDescriptor, _: c.struct_WGPURequestDeviceCallbackInfo) callconv(.c) c.struct_WGPUFuture {
    notImplemented("wgpuAdapterRequestDevice");
}

/// Stub: panics.
pub export fn wgpuBindGroupLayoutRelease(_: ?*c.struct_WGPUBindGroupLayoutImpl) callconv(.c) void {
    notImplemented("wgpuBindGroupLayoutRelease");
}

/// Stub: panics.
pub export fn wgpuBindGroupRelease(_: ?*c.struct_WGPUBindGroupImpl) callconv(.c) void {
    notImplemented("wgpuBindGroupRelease");
}

/// Stub: panics.
pub export fn wgpuBufferDestroy(_: ?*c.struct_WGPUBufferImpl) callconv(.c) void {
    notImplemented("wgpuBufferDestroy");
}

/// Stub: panics.
pub export fn wgpuBufferGetConstMappedRange(_: ?*c.struct_WGPUBufferImpl, _: usize, _: usize) callconv(.c) ?*const anyopaque {
    notImplemented("wgpuBufferGetConstMappedRange");
}

/// Stub: panics.
pub export fn wgpuBufferGetMappedRange(_: ?*c.struct_WGPUBufferImpl, _: usize, _: usize) callconv(.c) ?*anyopaque {
    notImplemented("wgpuBufferGetMappedRange");
}

/// Stub: panics.
pub export fn wgpuBufferGetSize(_: ?*c.struct_WGPUBufferImpl) callconv(.c) u64 {
    notImplemented("wgpuBufferGetSize");
}

/// Stub: panics.
pub export fn wgpuBufferMapAsync(_: ?*c.struct_WGPUBufferImpl, _: u64, _: usize, _: usize, _: c.struct_WGPUBufferMapCallbackInfo) callconv(.c) c.struct_WGPUFuture {
    notImplemented("wgpuBufferMapAsync");
}

/// Stub: panics.
pub export fn wgpuBufferRelease(_: ?*c.struct_WGPUBufferImpl) callconv(.c) void {
    notImplemented("wgpuBufferRelease");
}

/// Stub: panics.
pub export fn wgpuBufferUnmap(_: ?*c.struct_WGPUBufferImpl) callconv(.c) void {
    notImplemented("wgpuBufferUnmap");
}

/// Stub: panics.
pub export fn wgpuCommandBufferRelease(_: ?*c.struct_WGPUCommandBufferImpl) callconv(.c) void {
    notImplemented("wgpuCommandBufferRelease");
}

/// Stub: panics.
pub export fn wgpuCommandEncoderBeginComputePass(_: ?*c.struct_WGPUCommandEncoderImpl, _: [*c]const c.struct_WGPUComputePassDescriptor) callconv(.c) ?*c.struct_WGPUComputePassEncoderImpl {
    notImplemented("wgpuCommandEncoderBeginComputePass");
}

/// Stub: panics.
pub export fn wgpuCommandEncoderBeginRenderPass(_: ?*c.struct_WGPUCommandEncoderImpl, _: [*c]const c.struct_WGPURenderPassDescriptor) callconv(.c) ?*c.struct_WGPURenderPassEncoderImpl {
    notImplemented("wgpuCommandEncoderBeginRenderPass");
}

/// Stub: panics.
pub export fn wgpuCommandEncoderCopyBufferToBuffer(_: ?*c.struct_WGPUCommandEncoderImpl, _: ?*c.struct_WGPUBufferImpl, _: u64, _: ?*c.struct_WGPUBufferImpl, _: u64, _: u64) callconv(.c) void {
    notImplemented("wgpuCommandEncoderCopyBufferToBuffer");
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

/// Stub: panics.
pub export fn wgpuCommandEncoderFinish(_: ?*c.struct_WGPUCommandEncoderImpl, _: [*c]const c.struct_WGPUCommandBufferDescriptor) callconv(.c) ?*c.struct_WGPUCommandBufferImpl {
    notImplemented("wgpuCommandEncoderFinish");
}

/// Stub: panics.
pub export fn wgpuCommandEncoderRelease(_: ?*c.struct_WGPUCommandEncoderImpl) callconv(.c) void {
    notImplemented("wgpuCommandEncoderRelease");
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

/// Stub: panics.
pub export fn wgpuCreateInstance(_: [*c]const c.struct_WGPUInstanceDescriptor) callconv(.c) ?*c.struct_WGPUInstanceImpl {
    notImplemented("wgpuCreateInstance");
}

/// Stub: panics.
pub export fn wgpuDeviceCreateBindGroup(_: ?*c.struct_WGPUDeviceImpl, _: [*c]const c.struct_WGPUBindGroupDescriptor) callconv(.c) ?*c.struct_WGPUBindGroupImpl {
    notImplemented("wgpuDeviceCreateBindGroup");
}

/// Stub: panics.
pub export fn wgpuDeviceCreateBindGroupLayout(_: ?*c.struct_WGPUDeviceImpl, _: [*c]const c.struct_WGPUBindGroupLayoutDescriptor) callconv(.c) ?*c.struct_WGPUBindGroupLayoutImpl {
    notImplemented("wgpuDeviceCreateBindGroupLayout");
}

/// Stub: panics.
pub export fn wgpuDeviceCreateBuffer(_: ?*c.struct_WGPUDeviceImpl, _: [*c]const c.struct_WGPUBufferDescriptor) callconv(.c) ?*c.struct_WGPUBufferImpl {
    notImplemented("wgpuDeviceCreateBuffer");
}

/// Stub: panics.
pub export fn wgpuDeviceCreateCommandEncoder(_: ?*c.struct_WGPUDeviceImpl, _: [*c]const c.struct_WGPUCommandEncoderDescriptor) callconv(.c) ?*c.struct_WGPUCommandEncoderImpl {
    notImplemented("wgpuDeviceCreateCommandEncoder");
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

/// Stub: panics.
pub export fn wgpuDeviceGetQueue(_: ?*c.struct_WGPUDeviceImpl) callconv(.c) ?*c.struct_WGPUQueueImpl {
    notImplemented("wgpuDeviceGetQueue");
}

/// Stub: panics.
pub export fn wgpuDeviceHasFeature(_: ?*c.struct_WGPUDeviceImpl, _: c_uint) callconv(.c) u32 {
    notImplemented("wgpuDeviceHasFeature");
}

/// Stub: panics.
pub export fn wgpuDevicePoll(_: ?*c.struct_WGPUDeviceImpl, _: u32, _: [*c]const u64) callconv(.c) u32 {
    notImplemented("wgpuDevicePoll");
}

/// Stub: panics.
pub export fn wgpuDeviceRelease(_: ?*c.struct_WGPUDeviceImpl) callconv(.c) void {
    notImplemented("wgpuDeviceRelease");
}

/// Stub: panics.
pub export fn wgpuInstanceCreateSurface(_: ?*c.struct_WGPUInstanceImpl, _: [*c]const c.struct_WGPUSurfaceDescriptor) callconv(.c) ?*c.struct_WGPUSurfaceImpl {
    notImplemented("wgpuInstanceCreateSurface");
}

/// Stub: panics.
pub export fn wgpuInstanceProcessEvents(_: ?*c.struct_WGPUInstanceImpl) callconv(.c) void {
    notImplemented("wgpuInstanceProcessEvents");
}

/// Stub: panics.
pub export fn wgpuInstanceRelease(_: ?*c.struct_WGPUInstanceImpl) callconv(.c) void {
    notImplemented("wgpuInstanceRelease");
}

/// Stub: panics.
pub export fn wgpuInstanceRequestAdapter(_: ?*c.struct_WGPUInstanceImpl, _: [*c]const c.struct_WGPURequestAdapterOptions, _: c.struct_WGPURequestAdapterCallbackInfo) callconv(.c) c.struct_WGPUFuture {
    notImplemented("wgpuInstanceRequestAdapter");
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

/// Stub: panics.
pub export fn wgpuQueueGetTimestampPeriod(_: ?*c.struct_WGPUQueueImpl) callconv(.c) f32 {
    notImplemented("wgpuQueueGetTimestampPeriod");
}

/// Stub: panics.
pub export fn wgpuQueueRelease(_: ?*c.struct_WGPUQueueImpl) callconv(.c) void {
    notImplemented("wgpuQueueRelease");
}

/// Stub: panics.
pub export fn wgpuQueueSubmit(_: ?*c.struct_WGPUQueueImpl, _: usize, _: [*c]const ?*c.struct_WGPUCommandBufferImpl) callconv(.c) void {
    notImplemented("wgpuQueueSubmit");
}

/// Stub: panics.
pub export fn wgpuQueueWriteBuffer(_: ?*c.struct_WGPUQueueImpl, _: ?*c.struct_WGPUBufferImpl, _: u64, _: ?*const anyopaque, _: usize) callconv(.c) void {
    notImplemented("wgpuQueueWriteBuffer");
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
