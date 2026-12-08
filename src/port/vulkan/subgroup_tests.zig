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
const bt = @import("../buffer_tests.zig");
const ct = @import("../compute_tests.zig");
const dt = @import("../driver_tests.zig");
const adapter = @import("adapter.zig");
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
