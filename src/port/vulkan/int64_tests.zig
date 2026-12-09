//! N14b's `shader_int64` and `shader_int64_atomics` (native-features.md) on Vulkan, through the exported `wgpu*` functions against
//! `fake_vk.zig`: `shader_int64` is `shaderInt64`, `shader_int64_atomics` also `shaderBufferInt64Atomics` and
//! `shaderSharedInt64Atomics`, which the device enables only when asked for it, on the 1.3 path in `VkPhysicalDeviceVulkan12Features`
//! and on the 1.1 path in `VkPhysicalDeviceShaderAtomicInt64Features`, with `VK_KHR_shader_atomic_int64` below Vulkan 1.2. The fake
//! counts a module that declares `Int64` or `Int64Atomics` on a device that did not enable its feature.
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
const Rig = bt.Rig;

const int64 = abi.Feature.shader_int64;
const atomics = abi.Feature.shader_int64_atomics;
const only_int64 = [_]c.WGPUFeatureName{@backingInt(int64)};
const with_atomics = [_]c.WGPUFeatureName{@backingInt(atomics)};

test "shader-int64 enables shaderInt64, and shader-int64-atomics the atomics with it, on both paths, only when asked for" {
    for (dt.queue_paths) |fallback| {
        dt.usePath(fallback);
        defer dt.usePath(null);
        var rig: Rig = undefined;
        try rig.init(.{});
        try t.expect(port.wgpuAdapterHasFeature(rig.adapter, only_int64[0]) != 0 and port.wgpuAdapterHasFeature(rig.adapter, with_atomics[0]) != 0);
        try t.expect(port.wgpuDeviceHasFeature(rig.dev, only_int64[0]) == 0);
        try t.expect(!fake.seen.int64_enabled and !fake.seen.int64_buffer_atomics_enabled and !fake.seen.int64_shared_atomics_enabled);
        try rig.deinit();
        try rig.initWith(.{}, std.heap.page_allocator, true, &only_int64);
        try t.expect(port.wgpuDeviceHasFeature(rig.dev, only_int64[0]) != 0 and port.wgpuDeviceHasFeature(rig.dev, with_atomics[0]) == 0);
        try t.expect(fake.seen.int64_enabled and !fake.seen.int64_buffer_atomics_enabled and !fake.seen.int64_shared_atomics_enabled);
        try rig.deinit();
        try rig.initWith(.{}, std.heap.page_allocator, true, &with_atomics);
        // The atomics bring the type.
        try t.expect(port.wgpuDeviceHasFeature(rig.dev, with_atomics[0]) != 0 and port.wgpuDeviceHasFeature(rig.dev, only_int64[0]) != 0);
        try t.expect(fake.seen.int64_enabled and fake.seen.int64_buffer_atomics_enabled and fake.seen.int64_shared_atomics_enabled);
        // A 1.3 device on the 1.1 path has the structure of the extension in its core and enables no extension.
        try t.expect(!fake.seen.atomic_int64_extension_enabled);
        try t.expectEqual(@as(u32, 0), gpu.log.violations);
        try rig.deinit();
    }
}

test "a Vulkan 1.1 device reads and enables the atomics through VK_KHR_shader_atomic_int64, and has no shader-int64-atomics without it" {
    var v11 = dt.discreteDevice("v11");
    v11.desc.api_version = vk.makeVersion(1, 1, 128);
    v11.desc.features.uniform_buffer_standard_layout = false;
    var rig: Rig = undefined;
    try rig.initWith(.{ .devices = &.{v11} }, std.heap.page_allocator, true, &with_atomics);
    try t.expect(fake.seen.int64_enabled and fake.seen.int64_buffer_atomics_enabled and fake.seen.int64_shared_atomics_enabled);
    try t.expect(fake.seen.atomic_int64_extension_enabled);
    try t.expectEqual(@as(u32, 0), gpu.log.violations);
    try rig.deinit();
    // The type alone asks for no extension.
    try rig.initWith(.{ .devices = &.{v11} }, std.heap.page_allocator, true, &only_int64);
    try t.expect(fake.seen.int64_enabled and !fake.seen.atomic_int64_extension_enabled);
    try rig.deinit();
    // Without the atomics the fake offers no extension: the type is there, the atomics are not.
    v11.desc.features.shader_buffer_int64_atomics = false;
    try rig.init(.{ .devices = &.{v11} });
    try t.expect(port.wgpuAdapterHasFeature(rig.adapter, only_int64[0]) != 0 and port.wgpuAdapterHasFeature(rig.adapter, with_atomics[0]) == 0);
    try t.expectEqual(@as(u32, 0), gpu.log.violations);
    try rig.deinit();
}

test "a device without shaderInt64 has neither feature" {
    var weak = dt.discreteDevice("weak");
    weak.desc.features.shader_int64 = false;
    var rig: Rig = undefined;
    try rig.init(.{ .devices = &.{weak} });
    try t.expect(port.wgpuAdapterHasFeature(rig.adapter, only_int64[0]) == 0 and port.wgpuAdapterHasFeature(rig.adapter, with_atomics[0]) == 0);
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

test "the fake counts a module that declares Int64 or Int64Atomics on a device that did not enable it" {
    // Int64 and Int64Atomics.
    const caps = [_]u32{ 11, 12 };
    var rig: Rig = undefined;
    try rig.init(.{});
    for (caps, 1..) |cap, n| {
        port.wgpuShaderModuleRelease(moduleDeclaring(&rig, cap));
        try t.expectEqual(@as(u32, @intCast(n)), gpu.log.violations);
    }
    gpu.log.violations = 0;
    try rig.deinit();
    // The type enables the first only.
    try rig.initWith(.{}, std.heap.page_allocator, true, &only_int64);
    port.wgpuShaderModuleRelease(moduleDeclaring(&rig, 11));
    try t.expectEqual(@as(u32, 0), gpu.log.violations);
    port.wgpuShaderModuleRelease(moduleDeclaring(&rig, 12));
    try t.expectEqual(@as(u32, 1), gpu.log.violations);
    gpu.log.violations = 0;
    try rig.deinit();
    try rig.initWith(.{}, std.heap.page_allocator, true, &with_atomics);
    for (caps) |cap| port.wgpuShaderModuleRelease(moduleDeclaring(&rig, cap));
    try t.expectEqual(@as(u32, 0), gpu.log.violations);
    try rig.deinit();
}
