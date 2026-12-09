//! N12's `shader_f16` (native-features.md) on Vulkan, through the exported `wgpu*` functions against `fake_vk.zig`: the feature
//! needs `shaderFloat16` and the two 16-bit buffer access features (an f16 location goes through f32, so not
//! `storageInputOutput16`), which the device enables only when asked for it, on the 1.3 path
//! through `VkPhysicalDeviceVulkan11Features` and `VkPhysicalDeviceVulkan12Features` and on the 1.1 path through
//! `VkPhysicalDevice16BitStorageFeatures` and `VkPhysicalDeviceShaderFloat16Int8Features`, with `VK_KHR_shader_float16_int8` below
//! Vulkan 1.2. The fake counts a module that declares a capability of them on a device that did not enable its feature.
const std = @import("std");
const c = @import("c");
const abi = @import("shader_abi");
const vk = @import("../vk.zig");
const fake = @import("fake_vk.zig");
const gpu = @import("../fake/gpu.zig");
const bt = @import("buffer_tests.zig");
const ct = @import("compute_tests.zig");
const dt = @import("driver_tests.zig");
const port = @import("../port.zig");

const t = std.testing;
const vc = vk.c;
const Rig = bt.Rig;

const shader_f16 = [_]c.WGPUFeatureName{c.WGPUFeatureName_ShaderF16};

/// Whether the device enabled `shaderFloat16` and the two 16-bit buffer access features, all of them (true) or none (false), and
/// never `storageInputOutput16`.
fn enabled(all: bool) !void {
    inline for (.{ "float16_enabled", "storage_buffer_16_enabled", "uniform_buffer_16_enabled" }) |name| {
        try t.expectEqual(all, @field(fake.seen, name));
    }
    try t.expect(!fake.seen.input_output_16_enabled);
}

test "shader-f16 enables shaderFloat16 and the 16-bit storage features on both paths, only when asked for" {
    for (dt.queue_paths) |fallback| {
        dt.usePath(fallback);
        defer dt.usePath(null);
        var rig: Rig = undefined;
        try rig.init(.{});
        try t.expect(port.wgpuAdapterHasFeature(rig.adapter, shader_f16[0]) != 0);
        try t.expect(port.wgpuDeviceHasFeature(rig.dev, shader_f16[0]) == 0);
        try enabled(false);
        try rig.deinit();
        try rig.initWith(.{}, std.heap.page_allocator, true, &shader_f16);
        try t.expect(port.wgpuDeviceHasFeature(rig.dev, shader_f16[0]) != 0);
        try enabled(true);
        // A 1.3 device on the 1.1 path has the structure of VK_KHR_shader_float16_int8 in its core and enables no extension.
        try t.expect(!fake.seen.float16_int8_extension_enabled);
        try t.expectEqual(@as(u32, 0), gpu.log.violations);
        try rig.deinit();
    }
}

test "a Vulkan 1.1 device reads and enables shaderFloat16 through VK_KHR_shader_float16_int8, and has no shader-f16 without it" {
    var v11 = dt.discreteDevice("v11");
    v11.desc.api_version = vk.makeVersion(1, 1, 128);
    v11.desc.features.uniform_buffer_standard_layout = false;
    var rig: Rig = undefined;
    try rig.initWith(.{ .devices = &.{v11} }, std.heap.page_allocator, true, &shader_f16);
    try enabled(true);
    try t.expect(fake.seen.float16_int8_extension_enabled);
    try t.expectEqual(@as(u32, 0), gpu.log.violations);
    try rig.deinit();
    // Without shaderFloat16 the fake offers no extension, and the 16-bit storage features alone are not shader-f16.
    v11.desc.features.shader_float16 = false;
    try rig.init(.{ .devices = &.{v11} });
    try t.expect(port.wgpuAdapterHasFeature(rig.adapter, shader_f16[0]) == 0);
    try t.expectEqual(@as(u32, 0), gpu.log.violations);
    try rig.deinit();
}

test "a device without storageInputOutput16, as lavapipe is, has shader-f16 and enables it without that feature" {
    var lavapipe = dt.discreteDevice("llvmpipe");
    lavapipe.desc.features.storage_input_output_16 = false;
    var rig: Rig = undefined;
    try rig.init(.{ .devices = &.{lavapipe} });
    try t.expect(port.wgpuAdapterHasFeature(rig.adapter, shader_f16[0]) != 0);
    try rig.deinit();
    try rig.initWith(.{ .devices = &.{lavapipe} }, std.heap.page_allocator, true, &shader_f16);
    try t.expect(port.wgpuDeviceHasFeature(rig.dev, shader_f16[0]) != 0);
    try enabled(true);
    try t.expectEqual(@as(u32, 0), gpu.log.violations);
    try rig.deinit();
}

/// A module whose words declare `Shader` and `cap`, with a compute entry point `main`.
fn moduleDeclaring(rig: *Rig, cap: u32) c.WGPUShaderModule {
    const words = [_]u32{ 0x07230203, 0x00010300, 0, 8, 0, (2 << 16) | 17, 1, (2 << 16) | 17, cap };
    const entries = [_]abi.WgzEntryPoint{ct.entry("main", ct.compute, .{ 1, 1, 1 }, &.{})};
    var src: ct.Source = undefined;
    src.init(&words, &entries);
    return ct.module(rig, &src);
}

test "the fake counts a module that declares Float16 or a 16-bit access capability on a device that did not enable it" {
    // Float16, StorageBuffer16BitAccess, UniformAndStorageBuffer16BitAccess, StorageInputOutput16.
    const caps = [_]u32{ 9, 4433, 4434, 4436 };
    var rig: Rig = undefined;
    try rig.init(.{});
    for (caps, 1..) |cap, n| {
        port.wgpuShaderModuleRelease(moduleDeclaring(&rig, cap));
        try t.expectEqual(@as(u32, @intCast(n)), gpu.log.violations);
    }
    gpu.log.violations = 0;
    try rig.deinit();
    try rig.initWith(.{}, std.heap.page_allocator, true, &shader_f16);
    for (caps[0..3]) |cap| port.wgpuShaderModuleRelease(moduleDeclaring(&rig, cap));
    try t.expectEqual(@as(u32, 0), gpu.log.violations);
    // `shader_f16` does not enable `storageInputOutput16`, which no module of the emitter needs.
    port.wgpuShaderModuleRelease(moduleDeclaring(&rig, caps[3]));
    try t.expectEqual(@as(u32, 1), gpu.log.violations);
    gpu.log.violations = 0;
    try rig.deinit();
}
