//! The pipeline cache (native-features.md, N9) through the exported `wgpu*` functions against `fake_vk.zig`: a device made with a
//! `WgzDevicePipelineCache` makes every pipeline with its `VkPipelineCache`, the bytes `ext.devicePipelineCacheData` gives seed
//! the next device's, bytes that are damaged or from another device never reach the driver, and a cache the driver cannot make
//! leaves a device that works without one.
const std = @import("std");
const c = @import("c");
const abi = @import("shader_abi");
const vk = @import("../vk.zig");
const fake = @import("fake_vk.zig");
const bt = @import("buffer_tests.zig");
const ct = @import("compute_tests.zig");
const rt = @import("render_tests.zig");
const dt = @import("driver_tests.zig");
const port = @import("../port.zig");
const ext = @import("../ext.zig");
const pipeline_cache = @import("../pipeline_cache.zig");

const t = std.testing;
const vc = vk.c;
const Rig = bt.Rig;

/// A rig whose device keeps a pipeline cache seeded with `seed`, on the fake configured with `cfg`.
fn cachedRig(rig: *Rig, cfg: fake.Config, seed: []const u8) !void {
    const chain: abi.WgzDevicePipelineCache = .{ .chain = .{ .sType = abi.s_type_pipeline_cache }, .data = seed.ptr, .size = seed.len };
    try rig.initChained(cfg, std.heap.page_allocator, true, &.{}, &chain.chain);
}

const compute_entries = [_]abi.WgzEntryPoint{ct.entry("main", ct.compute, .{ 1, 1, 1 }, &.{})};

/// Makes and releases a compute pipeline and a render pipeline, each with an automatic layout.
fn makePipelines(rig: *Rig) !void {
    var src: ct.Source = undefined;
    src.init(&ct.plain_words, &compute_entries);
    const cm = ct.module(rig, &src);
    defer port.wgpuShaderModuleRelease(cm);
    const cp = ct.pipelineOf(rig, cm, null, "main");
    try t.expect(cp != null);
    port.wgpuComputePipelineRelease(cp);

    const rm = rt.moduleOf(rig, &rt.tri_entries);
    defer port.wgpuShaderModuleRelease(rm);
    var d: rt.Desc = undefined;
    d.init(rm, null);
    const rp = rt.pipelineOf(rig, &d);
    try t.expect(rp != null);
    port.wgpuRenderPipelineRelease(rp);
    try t.expectEqual(@as(usize, 0), rig.errorCount());
}

/// The bytes of the rig's device's cache (`ext.devicePipelineCacheData`), allocated from the testing allocator.
fn dataOf(rig: *Rig) ![]u8 {
    return ext.devicePipelineCacheData(rig.dev, t.allocator);
}

/// The backend data inside `bytes`, which must be a cache of the rig's device.
fn backendData(rig: *Rig, bytes: []const u8) ![]const u8 {
    const id = pipeline_cache.identityHash(rig.device.adapter.hal.identity());
    return pipeline_cache.unwrap(id, bytes) orelse error.TestUnexpectedResult;
}

test "a device made with a pipeline cache makes every pipeline with it; one made without keeps none" {
    var plain: Rig = undefined;
    try plain.init(.{});
    try makePipelines(&plain);
    try t.expectEqual(@as(u32, 0), fake.seen.pipeline_cache_creates);
    try t.expectEqual(@as(u32, 0), fake.seen.pipelines_cached);
    try t.expectEqual(@as(u32, 2), fake.seen.pipelines_uncached);
    const none = try dataOf(&plain);
    try t.expectEqual(@as(usize, 0), none.len);
    try plain.deinit();

    // The cache is found behind another chained struct, and no bytes at all start it empty.
    var rig: Rig = undefined;
    const cache: abi.WgzDevicePipelineCache = .{ .chain = .{ .sType = abi.s_type_pipeline_cache }, .data = null, .size = 0 };
    const other: abi.WgzSurfaceSourceComposition = .{ .chain = .{ .next = @constCast(&cache.chain), .sType = abi.s_type_surface_composition } };
    try rig.initChained(.{}, std.heap.page_allocator, true, &.{}, &other.chain);
    try makePipelines(&rig);
    try t.expectEqual(@as(u32, 1), fake.seen.pipeline_cache_creates);
    try t.expectEqual(@as(?u32, null), fake.seen.last_cache_seed);
    try t.expectEqual(@as(u32, 2), fake.seen.pipelines_cached);
    try t.expectEqual(@as(u32, 0), fake.seen.pipelines_uncached);
    try rig.deinit();
}

test "a cache's bytes seed the next device's cache, which every pipeline of that device is made with" {
    var first: Rig = undefined;
    try cachedRig(&first, .{}, "");
    try makePipelines(&first);
    const bytes = try dataOf(&first);
    defer t.allocator.free(bytes);
    try t.expectEqualSlices(u8, &fake.fakeCacheData(2), try backendData(&first, bytes));
    try first.deinit();

    var next: Rig = undefined;
    try cachedRig(&next, .{}, bytes);
    try t.expectEqual(@as(?u32, 2), fake.seen.last_cache_seed);
    try makePipelines(&next);
    try t.expectEqual(@as(u32, 2), fake.seen.pipelines_cached);
    try t.expectEqual(@as(u32, 0), fake.seen.pipelines_uncached);
    const again = try dataOf(&next);
    defer t.allocator.free(again);
    try t.expectEqualSlices(u8, &fake.fakeCacheData(4), try backendData(&next, again));
    try next.deinit();
}

test "damaged bytes and another device's never reach the driver: the cache starts empty, with no error" {
    var first: Rig = undefined;
    try cachedRig(&first, .{}, "");
    try makePipelines(&first);
    const bytes = try dataOf(&first);
    defer t.allocator.free(bytes);
    try first.deinit();

    var flipped = try t.allocator.dupe(u8, bytes);
    defer t.allocator.free(flipped);
    flipped[flipped.len - 1] ^= 1;
    const other_device = [_]fake.Device{dt.fakeDevice("another gpu", vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU)};
    const Case = struct { cfg: fake.Config, seed: []const u8 };
    const cases = [_]Case{
        .{ .cfg = .{}, .seed = flipped },
        .{ .cfg = .{}, .seed = bytes[0 .. bytes.len - 1] },
        .{ .cfg = .{}, .seed = "not a pipeline cache at all, but long enough to have a header" },
        .{ .cfg = .{ .devices = &other_device }, .seed = bytes },
    };
    for (cases) |case| {
        var rig: Rig = undefined;
        try cachedRig(&rig, case.cfg, case.seed);
        try t.expectEqual(@as(u32, 1), fake.seen.pipeline_cache_creates);
        try t.expectEqual(@as(?u32, null), fake.seen.last_cache_seed);
        try makePipelines(&rig);
        try t.expectEqual(@as(u32, 2), fake.seen.pipelines_cached);
        try rig.deinit();
    }
}

test "a pipeline cache the driver cannot make leaves a device that works without one" {
    var rig: Rig = undefined;
    try cachedRig(&rig, .{ .create_pipeline_cache = vc.VK_ERROR_OUT_OF_HOST_MEMORY }, "");
    try makePipelines(&rig);
    try t.expectEqual(@as(u32, 0), fake.seen.pipelines_cached);
    try t.expectEqual(@as(u32, 2), fake.seen.pipelines_uncached);
    // Its bytes hold no data: they seed nothing, but are still the device's.
    const bytes = try dataOf(&rig);
    defer t.allocator.free(bytes);
    try t.expectEqualStrings("", try backendData(&rig, bytes));
    try rig.deinit();
}

test "the cache's identity holds the Vulkan driver version and pipeline cache UUID, which no driver text need carry" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const before = pipeline_cache.identityHash(rig.device.adapter.hal.identity());
    try t.expectEqual(@as(usize, 20), rig.device.adapter.hal.identity().cache_key.len);
    try rig.deinit();
    var d = dt.discreteDevice("versions");
    std.mem.writeInt(u32, d.desc.cache_key[0..4], 0x1234, .little);
    d.desc.cache_key[4..].* = @splat(0xA5);
    try rig.init(.{ .devices = &.{d} });
    const key = rig.device.adapter.hal.identity().cache_key;
    try t.expectEqual(@as(u32, 0x1234), std.mem.readInt(u32, key[0..4], .little));
    try t.expectEqualSlices(u8, &@as([16]u8, @splat(0xA5)), key[4..20]);
    try t.expect(pipeline_cache.identityHash(rig.device.adapter.hal.identity()) != before);
    try rig.deinit();
}
