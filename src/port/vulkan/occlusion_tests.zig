//! Occlusion queries (native-features.md, N10) through the exported `wgpu*` functions against `fake_vk.zig`: a set of occlusion
//! queries needs no feature, a render pass names it, `beginOcclusionQuery` and `endOcclusionQuery` bracket draws inside the pass
//! with `vkCmdBeginQuery` and `vkCmdEndQuery` on queries reset before it, and `resolveQuerySet` copies what passed. The fake runs no
//! shader, so a query counts the draws it brackets; the devices' tests (`gpu_tests.zig`) see a covered draw pass nothing. Then one
//! case per validation rule.
const std = @import("std");
const c = @import("c");
const vk = @import("../vk.zig");
const fake = @import("fake_vk.zig");
const gpu = @import("../fake/gpu.zig");
const bt = @import("../buffer_tests.zig");
const tt = @import("../texture_tests.zig");
const rt = @import("../render_tests.zig");
const ct = @import("../compute_tests.zig");
const dt = @import("../driver_tests.zig");
const port = @import("../port.zig");

const t = std.testing;
const vc = vk.c;
const Rig = bt.Rig;

const resolve_usage = c.WGPUBufferUsage_QueryResolve | c.WGPUBufferUsage_CopySrc | c.WGPUBufferUsage_CopyDst;
const whole: u64 = std.math.maxInt(u64);

fn querySet(rig: *Rig, kind: c.WGPUQueryType, count: u32) c.WGPUQuerySet {
    return port.wgpuDeviceCreateQuerySet(rig.dev, &.{ .type = kind, .count = count });
}

/// A pass over the scene's target with `set` (or none) as its occlusion query set, and the scene's pipeline, group and vertices.
fn beginWith(scene: rt.Scene, enc: c.WGPUCommandEncoder, set: c.WGPUQuerySet) c.WGPURenderPassEncoder {
    const att: c.WGPURenderPassColorAttachment = .{ .view = scene.view, .depthSlice = tt.undefined_u32, .loadOp = c.WGPULoadOp_Clear, .storeOp = c.WGPUStoreOp_Store };
    const pass = port.wgpuCommandEncoderBeginRenderPass(enc, &.{ .colorAttachmentCount = 1, .colorAttachments = &att, .occlusionQuerySet = set });
    port.wgpuRenderPassEncoderSetPipeline(pass, scene.pipe);
    port.wgpuRenderPassEncoderSetBindGroup(pass, 0, scene.group, 0, null);
    port.wgpuRenderPassEncoderSetVertexBuffer(pass, 0, scene.vertices, 0, whole);
    return pass;
}

fn endPass(pass: c.WGPURenderPassEncoder) void {
    port.wgpuRenderPassEncoderEnd(pass);
    port.wgpuRenderPassEncoderRelease(pass);
}

fn finishError(rig: *Rig, enc: c.WGPUCommandEncoder) []const u8 {
    return rt.finishError(rig, enc);
}

fn value(index: usize, n: usize) u64 {
    return std.mem.readInt(u64, gpu.bufferContents(index).?[n * 8 ..][0..8], .little);
}

test "an occlusion query set needs no feature, and its queries bracket draws, are reset before the pass and resolve to what passed" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const out = rig.buffer(resolve_usage, 256);
    rig.write(out, 0, &@as([32]u8, @splat(0xFF)));
    const set = querySet(&rig, c.WGPUQueryType_Occlusion, 4);
    try t.expectEqual(@as(usize, 0), rig.errorCount());
    try t.expectEqual(@as(vc.VkQueryType, vc.VK_QUERY_TYPE_OCCLUSION), fake.seen.last_query_pool_type);
    const scene: rt.Scene = .init(&rig);
    const enc = rig.encoder();
    const pass = beginWith(scene, enc, set);
    port.wgpuRenderPassEncoderBeginOcclusionQuery(pass, 0);
    port.wgpuRenderPassEncoderDraw(pass, 3, 1, 0, 0);
    port.wgpuRenderPassEncoderDraw(pass, 3, 1, 0, 0);
    port.wgpuRenderPassEncoderEndOcclusionQuery(pass);
    port.wgpuRenderPassEncoderBeginOcclusionQuery(pass, 2); // brackets nothing
    port.wgpuRenderPassEncoderEndOcclusionQuery(pass);
    port.wgpuRenderPassEncoderDraw(pass, 3, 1, 0, 0); // outside every query
    endPass(pass);
    port.wgpuCommandEncoderResolveQuerySet(enc, set, 0, 4, out, 0);
    try t.expect(tt.submit(&rig, enc));
    try t.expectEqual(@as(usize, 0), rig.errorCount());
    try t.expectEqual(@as(u32, 2), fake.seen.occlusion_queries);
    // Queries 0 and 2 are reset before the pass (two runs); 1 and 3, which nothing wrote, are zero-filled.
    try t.expectEqual(@as(u32, 2), fake.seen.query_resets);
    try t.expectEqual(@as(u64, 2), value(0, 0));
    try t.expectEqual(@as(u64, 0), value(0, 1));
    try t.expectEqual(@as(u64, 0), value(0, 2));
    try t.expectEqual(@as(u64, 0), value(0, 3));
    scene.deinit();
    port.wgpuQuerySetRelease(set);
    port.wgpuBufferRelease(out);
    try rig.deinit();
}

test "occlusion queries: a missing set, an index outside it, a query begun twice, nesting, an unmatched end and one left open are refused" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const set = querySet(&rig, c.WGPUQueryType_Occlusion, 2);
    const scene: rt.Scene = .init(&rig);
    const Case = struct { set: bool, run: *const fn (c.WGPURenderPassEncoder) void, want: []const u8 };
    const cases = [_]Case{
        .{ .set = false, .run = struct {
            fn f(p: c.WGPURenderPassEncoder) void {
                port.wgpuRenderPassEncoderBeginOcclusionQuery(p, 0);
                port.wgpuRenderPassEncoderEndOcclusionQuery(p);
            }
        }.f, .want = "In wgpuCommandEncoderFinish: wgpuRenderPassEncoderBeginOcclusionQuery: the pass has no occlusion query set" },
        .{ .set = true, .run = struct {
            fn f(p: c.WGPURenderPassEncoder) void {
                port.wgpuRenderPassEncoderBeginOcclusionQuery(p, 2);
                port.wgpuRenderPassEncoderEndOcclusionQuery(p);
            }
        }.f, .want = "In wgpuCommandEncoderFinish: wgpuRenderPassEncoderBeginOcclusionQuery: the index 2 is not below the query set's 2 queries" },
        .{ .set = true, .run = struct {
            fn f(p: c.WGPURenderPassEncoder) void {
                port.wgpuRenderPassEncoderBeginOcclusionQuery(p, 1);
                port.wgpuRenderPassEncoderEndOcclusionQuery(p);
                port.wgpuRenderPassEncoderBeginOcclusionQuery(p, 1);
                port.wgpuRenderPassEncoderEndOcclusionQuery(p);
            }
        }.f, .want = "In wgpuCommandEncoderFinish: wgpuRenderPassEncoderBeginOcclusionQuery: the pass already wrote query 1" },
        .{ .set = true, .run = struct {
            fn f(p: c.WGPURenderPassEncoder) void {
                port.wgpuRenderPassEncoderBeginOcclusionQuery(p, 0);
                port.wgpuRenderPassEncoderBeginOcclusionQuery(p, 1);
            }
        }.f, .want = "In wgpuCommandEncoderFinish: wgpuRenderPassEncoderBeginOcclusionQuery: query 0 is still open (occlusion queries do not nest)" },
        .{ .set = true, .run = struct {
            fn f(p: c.WGPURenderPassEncoder) void {
                port.wgpuRenderPassEncoderEndOcclusionQuery(p);
            }
        }.f, .want = "In wgpuCommandEncoderFinish: wgpuRenderPassEncoderEndOcclusionQuery: no occlusion query is open" },
        .{ .set = true, .run = struct {
            fn f(p: c.WGPURenderPassEncoder) void {
                port.wgpuRenderPassEncoderBeginOcclusionQuery(p, 0);
            }
        }.f, .want = "In wgpuCommandEncoderFinish: wgpuRenderPassEncoderEnd: occlusion query 0 is still open" },
    };
    for (cases) |case| {
        const enc = rig.encoder();
        const pass = beginWith(scene, enc, if (case.set) set else null);
        case.run(pass);
        endPass(pass);
        try t.expectEqualStrings(case.want, finishError(&rig, enc));
    }
    try t.expectEqual(@as(u32, 0), fake.seen.occlusion_queries);
    scene.deinit();
    port.wgpuQuerySetRelease(set);
    try rig.deinit();
}

/// The fake devices of the running test: one that writes timestamps.
var devices: [1]fake.Device = undefined;

test "a render pass's occlusion query set is a usable occlusion set of the device, and an occlusion set takes no timestamps" {
    devices[0] = dt.fakeDevice("ts gpu", vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU);
    devices[0].desc.limits.timestampComputeAndGraphics = 1;
    devices[0].desc.timestamp_valid_bits = 64;
    var rig: Rig = undefined;
    try rig.initWith(.{ .devices = &devices }, std.heap.page_allocator, true, &.{c.WGPUFeatureName_TimestampQuery});
    const scene: rt.Scene = .init(&rig);
    const occlusion = querySet(&rig, c.WGPUQueryType_Occlusion, 2);
    const timestamps = querySet(&rig, c.WGPUQueryType_Timestamp, 2);
    const destroyed = querySet(&rig, c.WGPUQueryType_Occlusion, 2);
    port.wgpuQuerySetDestroy(destroyed);
    var second: ct.Second = .{};
    const other = second.init(&rig);
    const foreign = querySet(other, c.WGPUQueryType_Occlusion, 2);
    const Case = struct { set: c.WGPUQuerySet, timestamps: bool = false, want: []const u8 };
    const cases = [_]Case{
        .{ .set = destroyed, .want = "In wgpuCommandEncoderFinish: the occlusion query set: the query set was destroyed" },
        .{ .set = timestamps, .want = "In wgpuCommandEncoderFinish: the occlusion query set is not an occlusion set" },
        .{ .set = foreign, .want = "In wgpuCommandEncoderFinish: the occlusion query set belongs to another device than the encoder" },
        .{ .set = occlusion, .timestamps = true, .want = "In wgpuCommandEncoderFinish: the timestamp writes' query set is not a timestamp set" },
    };
    for (cases) |case| {
        const enc = rig.encoder();
        const att: c.WGPURenderPassColorAttachment = .{ .view = scene.view, .depthSlice = tt.undefined_u32, .loadOp = c.WGPULoadOp_Clear, .storeOp = c.WGPUStoreOp_Store };
        const tw: c.WGPUPassTimestampWrites = .{ .querySet = case.set, .beginningOfPassWriteIndex = 0, .endOfPassWriteIndex = 1 };
        const pass = port.wgpuCommandEncoderBeginRenderPass(enc, &.{
            .colorAttachmentCount = 1,
            .colorAttachments = &att,
            .occlusionQuerySet = if (case.timestamps) null else case.set,
            .timestampWrites = if (case.timestamps) &tw else null,
        });
        endPass(pass);
        try t.expectEqualStrings(case.want, finishError(&rig, enc));
    }
    scene.deinit();
    port.wgpuQuerySetRelease(foreign);
    second.deinit();
    port.wgpuQuerySetRelease(destroyed);
    port.wgpuQuerySetRelease(timestamps);
    port.wgpuQuerySetRelease(occlusion);
    try rig.deinit();
}
