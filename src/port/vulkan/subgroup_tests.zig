//! N13's `subgroups` (native-features.md) on Vulkan, through the exported `wgpu*` functions against `fake_vk.zig`: the feature is
//! reported where `VkPhysicalDeviceSubgroupProperties` (core in Vulkan 1.1, so on the 1.1 path too) says every operation of WGSL's
//! subgroup and quad functions runs in compute and fragment shaders, quad operations included. It enables nothing on the device. The
//! fake counts a module that declares a `GroupNonUniform` capability the device's operations lack.
const std = @import("std");
const c = @import("c");
const abi = @import("shader_abi");
const vk = @import("../vk.zig");
const fake = @import("fake_vk.zig");
const gpu = @import("../fake/gpu.zig");
const bt = @import("buffer_tests.zig");
const ct = @import("compute_tests.zig");
const dt = @import("driver_tests.zig");
const adapter = @import("adapter.zig");
const adapter_mod = @import("../adapter.zig");
const object = @import("../object.zig");
const port = @import("../port.zig");

const t = std.testing;
const vc = vk.c;
const Rig = bt.Rig;

const subgroups = [_]c.WGPUFeatureName{c.WGPUFeatureName_Subgroups};

/// Whether an adapter of a fake device with subgroup properties `sg` reports `subgroups`, on the 1.3 path.
fn reported(sg: adapter.Subgroup) !bool {
    var device = dt.discreteDevice("sg");
    device.desc.subgroup = sg;
    var rig: Rig = undefined;
    try rig.init(.{ .devices = &.{device} });
    const has = port.wgpuAdapterHasFeature(rig.adapter, subgroups[0]) != 0;
    try rig.deinit();
    return has;
}

test "subgroups are reported where every operation runs in compute and fragment shaders, on both paths" {
    for (dt.queue_paths) |fallback| {
        dt.usePath(fallback);
        defer dt.usePath(null);
        try t.expect(try reported(.{}));
    }
    // Vulkan 1.1 has the properties too.
    var v11 = dt.discreteDevice("v11");
    v11.desc.api_version = vk.makeVersion(1, 1, 128);
    v11.desc.features.uniform_buffer_standard_layout = false;
    var rig: Rig = undefined;
    try rig.init(.{ .devices = &.{v11} });
    try t.expect(port.wgpuAdapterHasFeature(rig.adapter, subgroups[0]) != 0);
    try rig.deinit();
}

test "a device lacking an operation, a stage or quad operations in compute has no subgroups" {
    const operations = [_]vc.VkSubgroupFeatureFlags{
        vc.VK_SUBGROUP_FEATURE_BASIC_BIT,
        vc.VK_SUBGROUP_FEATURE_VOTE_BIT,
        vc.VK_SUBGROUP_FEATURE_ARITHMETIC_BIT,
        vc.VK_SUBGROUP_FEATURE_BALLOT_BIT,
        vc.VK_SUBGROUP_FEATURE_SHUFFLE_BIT,
        vc.VK_SUBGROUP_FEATURE_SHUFFLE_RELATIVE_BIT,
        vc.VK_SUBGROUP_FEATURE_QUAD_BIT,
    };
    for (operations) |bit| try t.expect(!try reported(.{ .operations = adapter.Subgroup.needed_operations & ~bit }));
    // Clustered and rotate operations are not needed, and extra ones do no harm.
    try t.expect(try reported(.{ .operations = adapter.Subgroup.needed_operations | vc.VK_SUBGROUP_FEATURE_CLUSTERED_BIT }));
    try t.expect(!try reported(.{ .stages = vc.VK_SHADER_STAGE_COMPUTE_BIT }));
    try t.expect(!try reported(.{ .stages = vc.VK_SHADER_STAGE_FRAGMENT_BIT }));
    try t.expect(try reported(.{ .stages = adapter.Subgroup.needed_stages | vc.VK_SHADER_STAGE_VERTEX_BIT }));
    try t.expect(!try reported(.{ .quad_in_all_stages = false }));
}

test "asking for subgroups enables nothing on the device" {
    for (dt.queue_paths) |fallback| {
        dt.usePath(fallback);
        defer dt.usePath(null);
        var rig: Rig = undefined;
        try rig.initWith(.{}, std.heap.page_allocator, true, &subgroups);
        try t.expect(port.wgpuDeviceHasFeature(rig.dev, subgroups[0]) != 0);
        try t.expectEqual(@as(u32, 0), gpu.log.violations);
        try rig.deinit();
    }
}

/// A module whose words declare `Shader` and `cap`, with a compute entry point `main`.
fn moduleDeclaring(rig: *Rig, cap: u32) c.WGPUShaderModule {
    const words = [_]u32{ 0x07230203, 0x00010300, 0, 8, 0, (2 << 16) | 17, 1, (2 << 16) | 17, cap };
    const entries = [_]abi.WgzEntryPoint{ct.entry("main", ct.compute, .{ 1, 1, 1 }, &.{})};
    var src: ct.Source = undefined;
    src.init(&words, &entries);
    return ct.module(rig, &src);
}

test "the fake counts a module that declares a GroupNonUniform capability the device's operations lack" {
    // GroupNonUniform, Vote, Arithmetic, Ballot, Shuffle, ShuffleRelative and Quad.
    const caps = [_]u32{ 61, 62, 63, 64, 65, 66, 68 };
    var rig: Rig = undefined;
    try rig.init(.{});
    for (caps) |cap| port.wgpuShaderModuleRelease(moduleDeclaring(&rig, cap));
    try t.expectEqual(@as(u32, 0), gpu.log.violations);
    try rig.deinit();
    var none = dt.discreteDevice("none");
    none.desc.subgroup.operations = 0;
    try rig.init(.{ .devices = &.{none} });
    for (caps, 1..) |cap, n| {
        port.wgpuShaderModuleRelease(moduleDeclaring(&rig, cap));
        try t.expectEqual(@as(u32, @intCast(n)), gpu.log.violations);
    }
    gpu.log.violations = 0;
    try rig.deinit();
}

/// A device on the 1.3 path, or with `v11` on the Vulkan 1.1 path, with or without `shaderSubgroupExtendedTypes`.
fn extendedDevice(v11: bool, extended: bool) fake.Device {
    var d = dt.discreteDevice("ext");
    if (v11) {
        d.desc.api_version = vk.makeVersion(1, 1, 128);
        d.desc.features.uniform_buffer_standard_layout = false;
    }
    d.desc.features.shader_subgroup_extended_types = extended;
    return d;
}

test "a device that can do f16 reports subgroups only with shaderSubgroupExtendedTypes, on both paths; one that cannot do f16 needs none" {
    // WebGPU lets a module use subgroup operations on an f16 where it has both features, which Vulkan runs only with the feature.
    for ([_]bool{ false, true }) |v11| {
        var rig: Rig = undefined;
        try rig.init(.{ .devices = &.{extendedDevice(v11, true)} });
        try t.expect(port.wgpuAdapterHasFeature(rig.adapter, subgroups[0]) != 0);
        try t.expect(port.wgpuAdapterHasFeature(rig.adapter, c.WGPUFeatureName_ShaderF16) != 0);
        try rig.deinit();
        try rig.init(.{ .devices = &.{extendedDevice(v11, false)} });
        try t.expect(port.wgpuAdapterHasFeature(rig.adapter, subgroups[0]) == 0);
        try t.expect(port.wgpuAdapterHasFeature(rig.adapter, c.WGPUFeatureName_ShaderF16) != 0);
        try rig.deinit();
        // Without f16 nothing can use the types, so nothing is needed.
        var no_f16 = extendedDevice(v11, false);
        no_f16.desc.features.shader_float16 = false;
        try rig.init(.{ .devices = &.{no_f16} });
        try t.expect(port.wgpuAdapterHasFeature(rig.adapter, subgroups[0]) != 0);
        try rig.deinit();
    }
}

test "the device enables shaderSubgroupExtendedTypes (and its extension below Vulkan 1.2) when asked for subgroups and shader_f16 together, and only then" {
    const both = [_]c.WGPUFeatureName{ subgroups[0], c.WGPUFeatureName_ShaderF16 };
    const sets = [_][]const c.WGPUFeatureName{ &subgroups, &.{c.WGPUFeatureName_ShaderF16}, &both };
    for ([_]bool{ false, true }) |v11| {
        for (sets, [_]bool{ false, false, true }) |asked, want| {
            var rig: Rig = undefined;
            try rig.initWith(.{ .devices = &.{extendedDevice(v11, true)} }, std.heap.page_allocator, true, asked);
            try t.expectEqual(want, fake.seen.subgroup_extended_types_enabled);
            try t.expectEqual(want and v11, fake.seen.subgroup_extended_types_extension_enabled);
            try t.expectEqual(@as(u32, 0), gpu.log.violations);
            try rig.deinit();
        }
    }
}

/// A module whose compute entry point adds a half across the subgroup (`OpGroupNonUniformFAdd` on an `f16`).
fn moduleSubgroupAddingHalf(rig: *Rig) c.WGPUShaderModule {
    const words = [_]u32{
        0x07230203,     0x00010300,     0,              8, 0,
        (2 << 16) | 17, 1,              (2 << 16) | 17, 9, (2 << 16) | 17,
        61,             (2 << 16) | 17, 63,
        (3 << 16) | 22, 1, 16, // %1 = OpTypeFloat 16
        (4 << 16) | 21, 2, 32, 0, // %2 = OpTypeInt 32 0
        (4 << 16) | 43, 2, 3, 3, // %3 = OpConstant %2 3 (Subgroup scope)
        (3 << 16) | 1, 1, 4, // %4 = OpUndef %1
        (6 << 16) | 350, 1, 5, 3, 0, 4, // %5 = OpGroupNonUniformFAdd %1 %3 Reduce %4
    };
    const entries = [_]abi.WgzEntryPoint{ct.entry("main", ct.compute, .{ 1, 1, 1 }, &.{})};
    var src: ct.Source = undefined;
    src.init(&words, &entries);
    return ct.module(rig, &src);
}

test "the fake counts a subgroup operation on an f16 when shaderSubgroupExtendedTypes was not enabled" {
    const both = [_]c.WGPUFeatureName{ subgroups[0], c.WGPUFeatureName_ShaderF16 };
    var rig: Rig = undefined;
    try rig.initWith(.{}, std.heap.page_allocator, true, &both);
    port.wgpuShaderModuleRelease(moduleSubgroupAddingHalf(&rig));
    try t.expectEqual(@as(u32, 0), gpu.log.violations);
    try rig.deinit();
    // f16 alone does not enable it: the module is a violation (the port reads a module's requirements, not its instructions).
    try rig.initWith(.{}, std.heap.page_allocator, true, &.{c.WGPUFeatureName_ShaderF16});
    port.wgpuShaderModuleRelease(moduleSubgroupAddingHalf(&rig));
    try t.expectEqual(@as(u32, 1), gpu.log.violations);
    gpu.log.violations = 0;
    try rig.deinit();
}

test "the adapter's info carries the subgroup sizes with subgroups: the size control's range on Vulkan 1.3, else the one size; 0 without" {
    var d = dt.discreteDevice("sizes");
    d.desc.subgroup.size = 32;
    d.desc.subgroup.min_size = 16;
    d.desc.subgroup.max_size = 64;
    var rig: Rig = undefined;
    try rig.init(.{ .devices = &.{d} });
    var info = try adapter_mod.fillInfo(t.allocator, object.cast(adapter_mod.Adapter, rig.adapter, "test").hal.identity());
    try t.expectEqual(@as(u32, 16), info.subgroupMinSize);
    try t.expectEqual(@as(u32, 64), info.subgroupMaxSize);
    adapter_mod.freeInfo(t.allocator, info);
    try rig.deinit();
    // Below Vulkan 1.3 there is the one size.
    d.desc.api_version = vk.makeVersion(1, 2, 0);
    try rig.init(.{ .devices = &.{d} });
    info = try adapter_mod.fillInfo(t.allocator, object.cast(adapter_mod.Adapter, rig.adapter, "test").hal.identity());
    try t.expectEqual(@as(u32, 32), info.subgroupMinSize);
    try t.expectEqual(@as(u32, 32), info.subgroupMaxSize);
    adapter_mod.freeInfo(t.allocator, info);
    try rig.deinit();
    // A device without the feature has none.
    d.desc.subgroup.operations = 0;
    try rig.init(.{ .devices = &.{d} });
    info = try adapter_mod.fillInfo(t.allocator, object.cast(adapter_mod.Adapter, rig.adapter, "test").hal.identity());
    try t.expectEqual(@as(u32, 0), info.subgroupMinSize);
    try t.expectEqual(@as(u32, 0), info.subgroupMaxSize);
    adapter_mod.freeInfo(t.allocator, info);
    try rig.deinit();
}
