//! The pre-pass shader (`indirect_prepass.wgsl`) run through the WGSL front end's IR interpreter: what it writes for a record,
//! with no GPU, so a rule that a driver ignores where the tests run (Vulkan's `firstInstance` of a draw without
//! `drawIndirectFirstInstance`) is still read as the spec has it.
const std = @import("std");
const wgsl = @import("wgsl");
const interp = wgsl.ir_interp;
const internal_shaders = @import("internal_shaders.zig");

const t = std.testing;

/// The ten words of the shader's `Job`, in its order.
const Job = extern struct { src: u32, dst: u32, count: u32 = 1, stride: u32, kind: u32, first_instance: u32, limit: u32 = 0, constants: u32 = 0, count_src: u32 = 0xffff_ffff, count_dst: u32 = 0 };

/// Runs the shader for each record of `job` over `words` and returns them after, allocated in `arena`.
fn run(arena: std.mem.Allocator, words: []const u32, job: Job) ![]u32 {
    var result = try wgsl.compile(arena, .{ .path = "indirect_prepass.wgsl", .text = internal_shaders.indirect_prepass });
    const m = &result.module.?;
    var data_id: ?u32 = null;
    var job_id: ?u32 = null;
    for (m.globals, 0..) |g, i| {
        if (std.mem.eql(u8, g.name, "data")) data_id = @intCast(i);
        if (std.mem.eql(u8, g.name, "job")) job_id = @intCast(i);
    }
    const data = try arena.alloc(interp.V, words.len);
    for (data, words) |*d, w| d.* = .{ .u = w };
    const fields = try arena.alloc(interp.V, 10);
    for (fields, std.mem.bytesAsSlice(u32, std.mem.asBytes(&job))) |*f, w| f.* = .{ .u = w };
    var mc: interp.Machine = try .init(arena, m, &.{
        .{ .global = data_id.?, .value = .{ .agg = data } },
        .{ .global = job_id.?, .value = .{ .agg = fields } },
    });
    for (0..job.count) |i| {
        const id = try arena.alloc(interp.V, 3);
        id[0] = .{ .u = @intCast(i) };
        id[1] = .{ .u = 0 };
        id[2] = .{ .u = 0 };
        _ = try mc.call(m.entry_points[0].function, &.{.{ .agg = id }});
    }
    const out = try arena.alloc(u32, words.len);
    for (out, mc.globals[data_id.?].agg) |*o, v| o.* = v.u;
    return out;
}

test "without indirect_first_instance a record leaves the pre-pass with no instances and no first instance" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // Vulkan wants firstInstance 0 in the record without the feature (VUID-VkDrawIndirectCommand-firstInstance-00501 and
    // VkDrawIndexedIndirectCommand-firstInstance-00554), whatever the instance count.
    const plain = try run(a, &.{ 3, 1, 0, 5, 0, 0, 0, 0 }, .{ .src = 0, .dst = 4, .stride = 4, .kind = 0, .first_instance = 0 });
    try t.expectEqualSlices(u32, &.{ 3, 0, 0, 0 }, plain[4..8]);
    const indexed = try run(a, &.{ 3, 1, 0, 2, 5, 0, 0, 0, 0, 0 }, .{ .src = 0, .dst = 5, .stride = 5, .kind = 1, .first_instance = 0, .limit = 100 });
    try t.expectEqualSlices(u32, &.{ 0, 0, 0, 2, 0 }, indexed[5..10]);
    // A record without one is passed on as it is.
    const clean = try run(a, &.{ 3, 4, 7, 0, 0, 0, 0, 0 }, .{ .src = 0, .dst = 4, .stride = 4, .kind = 0, .first_instance = 0 });
    try t.expectEqualSlices(u32, &.{ 3, 4, 7, 0 }, clean[4..8]);
    // With the feature, the record is passed on as it is.
    const kept = try run(a, &.{ 3, 1, 0, 2, 5, 0, 0, 0, 0, 0 }, .{ .src = 0, .dst = 5, .stride = 5, .kind = 1, .first_instance = 1, .limit = 100 });
    try t.expectEqualSlices(u32, &.{ 3, 1, 0, 2, 5 }, kept[5..10]);
    const kept_plain = try run(a, &.{ 3, 1, 0, 5, 0, 0, 0, 0 }, .{ .src = 0, .dst = 4, .stride = 4, .kind = 0, .first_instance = 1 });
    try t.expectEqualSlices(u32, &.{ 3, 1, 0, 5 }, kept_plain[4..8]);
}
