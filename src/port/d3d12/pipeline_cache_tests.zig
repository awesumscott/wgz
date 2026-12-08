//! The pipeline cache on D3D12 (native-features.md, N9; d3d12-backend.md, "Native features on D3D12") against `fake_d3d12.zig`: a
//! device made with a `WgzDevicePipelineCache` looks every pipeline state up in its `ID3D12PipelineLibrary` and stores the ones it
//! makes, the serialised library seeds the next device's, bytes that are damaged or from another adapter never reach the runtime,
//! and a library the runtime will not read or cannot make leaves a device that works.
const std = @import("std");
const c = @import("c");
const abi = @import("shader_abi");
const shaders = @import("d3d12_test_shaders");
const d3d = @import("../d3d12.zig");
const port = @import("../port.zig");
const ext = @import("../ext.zig");
const object = @import("../object.zig");
const instance_mod = @import("../instance.zig");
const device_mod = @import("../device.zig");
const pipeline_cache = @import("../pipeline_cache.zig");
const fake = @import("fake_d3d12.zig");
const bt = @import("buffer_tests.zig");

const t = std.testing;
const dc = d3d.c;
const Rig = bt.Rig;

/// A rig on the fake configured with `cfg` whose device keeps a pipeline cache seeded with `seed`.
fn cachedRig(rig: *Rig, cfg: fake.Config, seed: []const u8) !void {
    var conf = cfg;
    if (conf.adapters.len == 0) conf.adapters = &.{.{ .name = "Arc" }};
    fake.reset(conf);
    const chain: abi.WgzDevicePipelineCache = .{ .chain = .{ .sType = abi.s_type_pipeline_cache }, .data = seed.ptr, .size = seed.len };
    try rig.initChained(try instance_mod.Instance.create(std.heap.page_allocator, true, fake.source(), .{}), bt.d3d12_only, &chain.chain);
}

fn endRig(rig: *Rig) !void {
    try t.expectEqual(@as(usize, 0), rig.result.errors);
    rig.deinit();
    try fake.expectNothingLive();
}

fn module(rig: *Rig, code: abi.ShaderCode) c.WGPUShaderModule {
    var dxil: abi.WgzShaderSourceDXIL = .{ .chain = .{ .next = @constCast(&code.reflection.chain), .sType = abi.s_type_dxil }, .entry_count = code.dxil.len, .entries = code.dxil.ptr };
    return port.wgpuDeviceCreateShaderModule(rig.dev, &.{ .nextInChain = &dxil.chain });
}

fn name(comptime s: []const u8) c.WGPUStringView {
    return .{ .data = s.ptr, .length = s.len };
}

/// Makes and releases a compute pipeline and a render pipeline, each with an automatic layout.
fn makePipelines(rig: *Rig) !void {
    const cm = module(rig, shaders.increment);
    defer port.wgpuShaderModuleRelease(cm);
    const cp = port.wgpuDeviceCreateComputePipeline(rig.dev, &.{ .compute = .{ .module = cm, .entryPoint = name("main") } });
    try t.expect(cp != null);
    port.wgpuComputePipelineRelease(cp);

    const rm = module(rig, shaders.index_points);
    defer port.wgpuShaderModuleRelease(rm);
    const target: c.WGPUColorTargetState = .{ .format = c.WGPUTextureFormat_RGBA8Unorm, .writeMask = c.WGPUColorWriteMask_All };
    const frag: c.WGPUFragmentState = .{ .module = rm, .entryPoint = name("fs"), .targetCount = 1, .targets = &target };
    const rp = port.wgpuDeviceCreateRenderPipeline(rig.dev, &.{
        .vertex = .{ .module = rm, .entryPoint = name("vs") },
        .primitive = .{ .topology = c.WGPUPrimitiveTopology_PointList },
        .multisample = .{ .count = 1, .mask = 0xFFFF_FFFF },
        .fragment = &frag,
    });
    try t.expect(rp != null);
    port.wgpuRenderPipelineRelease(rp);
    try t.expectEqual(@as(usize, 0), rig.result.errors);
}

fn dataOf(rig: *Rig) ![]u8 {
    return ext.devicePipelineCacheData(rig.dev, t.allocator);
}

/// The library bytes inside `bytes`, which must be a cache of the rig's device.
fn backendData(rig: *Rig, bytes: []const u8) ![]const u8 {
    const dev = object.cast(device_mod.Device, rig.dev, "test");
    const id = pipeline_cache.identityHash(dev.adapter.hal.identity());
    return pipeline_cache.unwrap(id, bytes) orelse error.TestUnexpectedResult;
}

/// The bytes of a device's cache after it made `makePipelines`'s two states.
fn twoStates() ![]u8 {
    var rig: Rig = undefined;
    try cachedRig(&rig, .{}, "");
    try makePipelines(&rig);
    const bytes = try dataOf(&rig);
    errdefer t.allocator.free(bytes);
    try endRig(&rig);
    return bytes;
}

test "a D3D12 device made with a pipeline cache looks each state up in its library and stores those it makes" {
    var rig: Rig = undefined;
    fake.reset(.{ .adapters = &.{.{ .name = "Arc" }} });
    try rig.initOn(try instance_mod.Instance.create(std.heap.page_allocator, true, fake.source(), .{}), bt.d3d12_only);
    try makePipelines(&rig);
    try t.expectEqual(@as(u32, 0), fake.seen.library_creates);
    try t.expectEqual(@as(u32, 0), fake.seen.library_misses);
    try endRig(&rig);

    try cachedRig(&rig, .{}, "");
    try t.expectEqual(@as(u32, 1), fake.seen.library_creates);
    try t.expectEqual(@as(?u32, null), fake.seen.last_library_seed);
    try makePipelines(&rig);
    try t.expectEqual(@as(u32, 2), fake.seen.library_misses);
    try t.expectEqual(@as(u32, 2), fake.seen.library_stores);
    try t.expectEqual(@as(u32, 0), fake.seen.library_loads);
    try endRig(&rig);
}

test "a serialised library seeds the next D3D12 device's, which then makes no state it holds" {
    const bytes = try twoStates();
    defer t.allocator.free(bytes);
    var rig: Rig = undefined;
    try cachedRig(&rig, .{}, bytes);
    try t.expectEqual(@as(?u32, 2), fake.seen.last_library_seed);
    const made = fake.seen.pipelines_made;
    try makePipelines(&rig);
    try t.expectEqual(@as(u32, 2), fake.seen.library_loads);
    try t.expectEqual(@as(u32, 0), fake.seen.library_misses);
    try t.expectEqual(@as(u32, 0), fake.seen.library_stores);
    // The fake makes a loaded state again from its description, and counts it as made: the two loads.
    try t.expectEqual(made + 2, fake.seen.pipelines_made);
    const again = try dataOf(&rig);
    defer t.allocator.free(again);
    try t.expectEqualSlices(u8, try backendData(&rig, bytes), try backendData(&rig, again));
    try endRig(&rig);
}

test "damaged bytes and another adapter's never reach the D3D12 runtime: the library starts empty, with no error" {
    const bytes = try twoStates();
    defer t.allocator.free(bytes);
    const flipped = try t.allocator.dupe(u8, bytes);
    defer t.allocator.free(flipped);
    flipped[flipped.len - 3] ^= 1;
    const Case = struct { cfg: fake.Config, seed: []const u8 };
    const cases = [_]Case{
        .{ .cfg = .{}, .seed = flipped },
        .{ .cfg = .{}, .seed = bytes[0 .. bytes.len - 1] },
        .{ .cfg = .{ .adapters = &.{.{ .name = "another adapter" }} }, .seed = bytes },
    };
    for (cases) |case| {
        var rig: Rig = undefined;
        try cachedRig(&rig, case.cfg, case.seed);
        try t.expectEqual(@as(u32, 1), fake.seen.library_creates);
        try t.expectEqual(@as(?u32, null), fake.seen.last_library_seed);
        try makePipelines(&rig);
        try t.expectEqual(@as(u32, 2), fake.seen.library_stores);
        try endRig(&rig);
    }
}

test "a library the D3D12 runtime will not read is replaced by an empty one" {
    const bytes = try twoStates();
    defer t.allocator.free(bytes);
    var rig: Rig = undefined;
    try cachedRig(&rig, .{ .library_seed_result = d3d.D3D12_ERROR_DRIVER_VERSION_MISMATCH }, bytes);
    try t.expectEqual(@as(u32, 1), fake.seen.library_creates);
    try t.expectEqual(@as(?u32, null), fake.seen.last_library_seed);
    try makePipelines(&rig);
    try t.expectEqual(@as(u32, 2), fake.seen.library_stores);
    try endRig(&rig);
}

test "a D3D12 device without ID3D12Device1, or whose library cannot be made, works without one" {
    for ([_]fake.Config{ .{ .device1 = false }, .{ .fail_method = "CreatePipelineLibrary" } }) |cfg| {
        var rig: Rig = undefined;
        try cachedRig(&rig, cfg, "");
        try makePipelines(&rig);
        try t.expectEqual(@as(u32, 0), fake.seen.library_creates);
        try t.expectEqual(@as(u32, 0), fake.seen.library_misses);
        const bytes = try dataOf(&rig);
        defer t.allocator.free(bytes);
        try t.expectEqualStrings("", try backendData(&rig, bytes));
        try endRig(&rig);
    }
}

test "a library that cannot be serialised gives bytes that seed nothing" {
    var rig: Rig = undefined;
    try cachedRig(&rig, .{ .fail_method = "Serialize" }, "");
    try makePipelines(&rig);
    const bytes = try dataOf(&rig);
    defer t.allocator.free(bytes);
    try t.expectEqualStrings("", try backendData(&rig, bytes));
    try endRig(&rig);
}
