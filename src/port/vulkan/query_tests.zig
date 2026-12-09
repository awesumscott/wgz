//! Query sets, render-pass timestamp writes and `resolveQuerySet` (slice c5), through the exported `wgpu*` functions against
//! `fake_vk.zig`: the Vulkan calls the port makes and the values the fake GPU's clock writes, the zero-fill of queries nothing wrote,
//! the feature rules, and one test per validation rule.
const std = @import("std");
const c = @import("c");
const vk = @import("../vk.zig");
const errors = @import("../errors.zig");
const adapter_mod = @import("../adapter.zig");
const vk_adapter = @import("adapter.zig");
const fake = @import("fake_vk.zig");
const gpu = @import("../fake/gpu.zig");
const dt = @import("driver_tests.zig");
const bt = @import("buffer_tests.zig");
const tt = @import("texture_tests.zig");
const port = @import("../port.zig");

const t = std.testing;
const vc = vk.c;
const Rig = bt.Rig;

const rgba8 = tt.rgba8;
const attachment = tt.attachment;
const viewOf = tt.viewOf;
const simple = tt.simple;
const submit = tt.submit;
const undefined_index: u32 = std.math.maxInt(u32);

const timestamp_feature = [_]c.WGPUFeatureName{c.WGPUFeatureName_TimestampQuery};
const resolve_usage = c.WGPUBufferUsage_QueryResolve | c.WGPUBufferUsage_CopySrc | c.WGPUBufferUsage_CopyDst;

/// A fake GPU that writes timestamps, with `valid_bits` valid bits in its queue family.
fn tsDevice(valid_bits: u32) fake.Device {
    var d = dt.fakeDevice("ts gpu", vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU);
    d.desc.limits.timestampComputeAndGraphics = 1;
    d.desc.timestamp_valid_bits = valid_bits;
    return d;
}

/// The fake devices of the running test: the fake reads them until the next reset, so they outlive the call that sets them.
var devices: [1]fake.Device = undefined;

/// A rig whose device was requested with `timestamp_query` on a GPU with `bits` valid bits.
fn initTs(rig: *Rig, bits: u32) !void {
    try initTsWith(rig, bits, .{});
}

fn initTsWith(rig: *Rig, bits: u32, cfg: fake.Config) !void {
    devices[0] = tsDevice(bits);
    var config = cfg;
    config.devices = &devices;
    try rig.initWith(config, std.heap.page_allocator, true, &timestamp_feature);
}

fn querySet(rig: *Rig, count: u32) c.WGPUQuerySet {
    const d: c.WGPUQuerySetDescriptor = .{ .type = c.WGPUQueryType_Timestamp, .count = count };
    return port.wgpuDeviceCreateQuerySet(rig.dev, &d);
}

fn writes(set: c.WGPUQuerySet, begin: u32, end: u32) c.WGPUPassTimestampWrites {
    return .{ .querySet = set, .beginningOfPassWriteIndex = begin, .endOfPassWriteIndex = end };
}

/// Records a pass over `view` that writes `tw`, ended.
fn timedPass(enc: c.WGPUCommandEncoder, view: c.WGPUTextureView, tw: *const c.WGPUPassTimestampWrites) void {
    const att: c.WGPURenderPassColorAttachment = .{ .view = view, .depthSlice = tt.undefined_u32, .loadOp = c.WGPULoadOp_Clear, .storeOp = c.WGPUStoreOp_Store };
    const d: c.WGPURenderPassDescriptor = .{ .colorAttachmentCount = 1, .colorAttachments = &att, .timestampWrites = tw };
    const pass = port.wgpuCommandEncoderBeginRenderPass(enc, &d);
    port.wgpuRenderPassEncoderEnd(pass);
    port.wgpuRenderPassEncoderRelease(pass);
}

fn finishError(rig: *Rig, enc: c.WGPUCommandEncoder) []const u8 {
    const before = rig.errorCount();
    const cb = port.wgpuCommandEncoderFinish(enc, null);
    port.wgpuCommandBufferRelease(cb);
    port.wgpuCommandEncoderRelease(enc);
    return if (rig.errorCount() == before) "" else rig.lastError();
}

fn value(index: usize, n: usize) u64 {
    return std.mem.readInt(u64, gpu.bufferContents(index).?[n * 8 ..][0..8], .little);
}

// ---------------------------------------------------------------- features

test "timestamp_query is reported when the device writes timestamps from every queue, its family has valid bits and the period is above 0" {
    var d: vk_adapter.Description = .{};
    try t.expect(!vk_adapter.featuresFor(&d).contains(.timestamp_query)); // typical limits write none
    d.limits.timestampComputeAndGraphics = 1;
    d.limits.timestampPeriod = 52.083;
    try t.expect(vk_adapter.featuresFor(&d).contains(.timestamp_query));
    d.timestamp_valid_bits = 0;
    try t.expect(!vk_adapter.featuresFor(&d).contains(.timestamp_query));
    d.timestamp_valid_bits = 36;
    d.limits.timestampPeriod = 0;
    try t.expect(!vk_adapter.featuresFor(&d).contains(.timestamp_query));
    d.limits.timestampPeriod = 1;
    d.limits.timestampComputeAndGraphics = 0;
    try t.expect(!vk_adapter.featuresFor(&d).contains(.timestamp_query));
}

test "the adapter and the device report timestamp_query, and the valid bits come from the queue family" {
    var rig: Rig = undefined;
    try initTs(&rig, 36);
    try t.expectEqual(@as(u32, 1), port.wgpuAdapterHasFeature(rig.adapter, c.WGPUFeatureName_TimestampQuery));
    try t.expectEqual(@as(u32, 1), port.wgpuDeviceHasFeature(rig.dev, c.WGPUFeatureName_TimestampQuery));
    try t.expectEqual(@as(u32, 36), rig.device.adapter.hal.vulkan.desc.timestamp_valid_bits);
    try t.expectEqual(@as(f32, 52.083), port.wgpuQueueGetTimestampPeriod(rig.queue));
    try rig.deinit();
}

test "a device whose queue family has no valid bits does not report timestamp_query" {
    var rig: Rig = undefined;
    devices[0] = tsDevice(0);
    try rig.init(.{ .devices = &devices });
    try t.expectEqual(@as(u32, 0), port.wgpuAdapterHasFeature(rig.adapter, c.WGPUFeatureName_TimestampQuery));
    try rig.deinit();
}

// ---------------------------------------------------------------- query sets

test "a query set is a timestamp pool of its count, GetCount answers it and the pool goes with the last release" {
    var rig: Rig = undefined;
    try initTs(&rig, 64);
    const set = querySet(&rig, 6);
    try t.expectEqual(@as(usize, 0), rig.errorCount());
    try t.expectEqual(@as(u32, 6), port.wgpuQuerySetGetCount(set));
    try t.expectEqual(@as(i32, 1), fake.seen.live_query_pools);
    try t.expectEqual(@as(vc.VkQueryType, vc.VK_QUERY_TYPE_TIMESTAMP), fake.seen.last_query_pool_type);
    try t.expectEqual(@as(u32, 6), fake.seen.last_query_pool_count);
    port.wgpuQuerySetRelease(set);
    try t.expectEqual(@as(i32, 0), fake.seen.live_query_pools);
    try rig.deinit();
}

test "Destroy frees the pool at once when nothing uses it, twice is fine and the count stays" {
    var rig: Rig = undefined;
    try initTs(&rig, 64);
    const set = querySet(&rig, 2);
    port.wgpuQuerySetDestroy(set);
    port.wgpuQuerySetDestroy(set);
    try t.expectEqual(@as(i32, 0), fake.seen.live_query_pools);
    try t.expectEqual(@as(u32, 2), port.wgpuQuerySetGetCount(set));
    try t.expectEqual(@as(usize, 0), rig.errorCount());
    port.wgpuQuerySetRelease(set);
    try rig.deinit();
}

test "query set descriptor rules" {
    var rig: Rig = undefined;
    try initTs(&rig, 64);
    var d: c.WGPUQuerySetDescriptor = .{ .type = c.WGPUQueryType_Occlusion, .count = 0 };
    var set = port.wgpuDeviceCreateQuerySet(rig.dev, &d);
    try t.expectEqualStrings("In wgpuDeviceCreateQuerySet: the count 0 is not from 1 to 4096", rig.lastError());
    port.wgpuQuerySetRelease(set);
    d = .{ .type = c.WGPUQueryType_Timestamp, .count = 0 };
    set = port.wgpuDeviceCreateQuerySet(rig.dev, &d);
    try t.expectEqualStrings("In wgpuDeviceCreateQuerySet: the count 0 is not from 1 to 4096", rig.lastError());
    port.wgpuQuerySetRelease(set);
    d.count = 4097;
    set = port.wgpuDeviceCreateQuerySet(rig.dev, &d);
    try t.expectEqualStrings("In wgpuDeviceCreateQuerySet: the count 4097 is not from 1 to 4096", rig.lastError());
    port.wgpuQuerySetRelease(set);
    d.count = 4096;
    set = port.wgpuDeviceCreateQuerySet(rig.dev, &d);
    try t.expectEqual(@as(usize, 3), rig.errorCount());
    try t.expectEqual(@as(i32, 1), fake.seen.live_query_pools); // the invalid ones made no pool
    port.wgpuQuerySetRelease(set);
    try rig.deinit();
}

test "a timestamp set needs the feature on the device, whatever the adapter has" {
    var rig: Rig = undefined;
    devices[0] = tsDevice(64);
    try rig.init(.{ .devices = &devices }); // the adapter has it, the device did not ask
    const set = querySet(&rig, 2);
    try t.expectEqualStrings("In wgpuDeviceCreateQuerySet: a timestamp query set needs the timestamp-query feature on the device", rig.lastError());
    try t.expectEqual(@as(i32, 0), fake.seen.live_query_pools);
    port.wgpuQuerySetRelease(set);
    try rig.deinit();
}

test "a failed pool creation makes an invalid set with an out-of-memory error and the next one works" {
    var rig: Rig = undefined;
    try initTs(&rig, 64);
    fake.config.fail_at = fake.seen.counted_calls;
    var set = querySet(&rig, 2);
    try t.expect(fake.seen.failed_a_call);
    try t.expectEqualStrings("In wgpuDeviceCreateQuerySet: cannot create the query set: OutOfDeviceMemory", rig.lastError());
    try t.expectEqual(@as(i32, 0), fake.seen.live_query_pools);
    port.wgpuQuerySetRelease(set);
    fake.config.fail_at = null;
    set = querySet(&rig, 2);
    try t.expectEqual(@as(i32, 1), fake.seen.live_query_pools);
    try t.expectEqual(@as(usize, 1), rig.errorCount());
    port.wgpuQuerySetRelease(set);
    try rig.deinit();
}

test "a query set made on a lost device is invalid and nothing is reported" {
    var rig: Rig = undefined;
    try initTs(&rig, 64);
    fake.config.fail_at = fake.seen.counted_calls; // vkCreateQueryPool
    fake.config.fail_result = vc.VK_ERROR_DEVICE_LOST;
    const first = querySet(&rig, 2);
    try t.expect(rig.device.isLost());
    fake.config.fail_at = null;
    const errors_before = rig.errorCount();
    const later = querySet(&rig, 3);
    try t.expectEqual(errors_before, rig.errorCount());
    try t.expectEqual(@as(i32, 0), fake.seen.live_query_pools);
    try t.expectEqual(@as(u32, 3), port.wgpuQuerySetGetCount(later));
    port.wgpuQuerySetRelease(later);
    port.wgpuQuerySetRelease(first);
    try rig.deinit();
}

test "a host allocation that fails while the encoder notes the queries a pass writes fails the encoder and leaks nothing" {
    var failing: bt.FailOnce = .{ .backing = t.allocator, .fail_at = std.math.maxInt(usize) };
    devices[0] = tsDevice(64);
    var rig: Rig = undefined;
    try rig.initWith(.{ .devices = &devices }, failing.allocator(), true, &timestamp_feature);
    const out = rig.buffer(resolve_usage, 512);
    const tex = simple(&rig, 4, 4, rgba8, attachment);
    const view = viewOf(tex);
    var out_of_memory: usize = 0;
    // A set of the most queries takes more room for its flags than the encoder's arena has left, so the arena asks the host.
    for ([_]u32{4096}) |count| {
        const set = querySet(&rig, count);
        var j: usize = 0;
        while (true) : (j += 1) {
            failing.failed = false;
            failing.fail_at = failing.index + j;
            const enc = rig.encoder();
            const att: c.WGPURenderPassColorAttachment = .{ .view = view, .depthSlice = tt.undefined_u32, .loadOp = c.WGPULoadOp_Clear, .storeOp = c.WGPUStoreOp_Store };
            const tw = writes(set, 0, count - 1);
            const d: c.WGPURenderPassDescriptor = .{ .colorAttachmentCount = 1, .colorAttachments = &att, .timestampWrites = &tw };
            if (port.wgpuCommandEncoderBeginRenderPass(enc, &d)) |pass| {
                port.wgpuRenderPassEncoderEnd(pass);
                port.wgpuRenderPassEncoderRelease(pass);
            }
            port.wgpuCommandEncoderResolveQuerySet(enc, set, 0, 1, out, 0);
            if (port.wgpuCommandEncoderFinish(enc, null)) |cb| port.wgpuCommandBufferRelease(cb);
            port.wgpuCommandEncoderRelease(enc);
            failing.fail_at = std.math.maxInt(usize);
            if (!failing.failed) break;
            out_of_memory += 1;
            try t.expect(j < 200);
        }
        port.wgpuQuerySetRelease(set);
    }
    try t.expect(out_of_memory > 0);
    port.wgpuTextureViewRelease(view);
    port.wgpuTextureRelease(tex);
    port.wgpuBufferRelease(out);
    try rig.deinit();
}

// ---------------------------------------------------------------- timestamp writes and resolve

test "a pass's timestamps are written around it in a reset pool, and resolve copies them in query order" {
    var rig: Rig = undefined;
    try initTs(&rig, 64);
    const out = rig.buffer(resolve_usage, 512);
    const tex = simple(&rig, 4, 4, rgba8, attachment);
    const view = viewOf(tex);
    const set = querySet(&rig, 4);
    const enc = rig.encoder();
    timedPass(enc, view, &writes(set, 0, 1));
    port.wgpuCommandEncoderResolveQuerySet(enc, set, 0, 2, out, 256);
    try t.expect(submit(&rig, enc));
    try t.expectEqual(@as(usize, 0), rig.errorCount());
    // adjacent indices are one reset; the clock ticks once per write, begin first
    try t.expectEqual(@as(u32, 1), fake.seen.query_resets);
    try t.expectEqual(@as(u32, 2), gpu.log.timestamp_writes);
    try t.expectEqual(@as(u32, 0), gpu.log.timestamp_log[0].?.query);
    try t.expectEqual(@as(u32, 1), gpu.log.timestamp_log[1].?.query);
    try t.expectEqual(vc.VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT, gpu.log.timestamp_log[0].?.stage);
    try t.expectEqual(@as(u64, 1000), value(0, 32));
    try t.expectEqual(@as(u64, 2000), value(0, 33));
    // one copy of both, 64-bit and waiting, at the offset asked
    try t.expectEqual(@as(u32, 1), fake.seen.query_copies);
    try t.expectEqual(@as(u32, 2), fake.seen.last_copy_queries);
    try t.expectEqual(@as(u64, 256), fake.seen.last_copy_dst_offset);
    try t.expectEqual(@as(u64, 8), fake.seen.last_copy_stride);
    try t.expectEqual(@as(u32, vc.VK_QUERY_RESULT_64_BIT | vc.VK_QUERY_RESULT_WAIT_BIT), fake.seen.last_copy_flags);
    port.wgpuQuerySetRelease(set);
    port.wgpuTextureViewRelease(view);
    port.wgpuTextureRelease(tex);
    port.wgpuBufferRelease(out);
    try rig.deinit();
}

test "indices that are not adjacent are reset one by one, and a single end index writes just that one" {
    var rig: Rig = undefined;
    try initTs(&rig, 64);
    const tex = simple(&rig, 4, 4, rgba8, attachment);
    const view = viewOf(tex);
    const set = querySet(&rig, 8);
    var enc = rig.encoder();
    timedPass(enc, view, &writes(set, 5, 2));
    try t.expect(submit(&rig, enc));
    try t.expectEqual(@as(u32, 2), fake.seen.query_resets);
    try t.expectEqual(@as(u32, 5), gpu.log.timestamp_log[0].?.query);
    try t.expectEqual(@as(u32, 2), gpu.log.timestamp_log[1].?.query);
    enc = rig.encoder();
    timedPass(enc, view, &writes(set, undefined_index, 7));
    try t.expect(submit(&rig, enc));
    try t.expectEqual(@as(u32, 3), fake.seen.query_resets);
    try t.expectEqual(@as(u32, 3), gpu.log.timestamp_writes);
    try t.expectEqual(@as(u32, 7), gpu.log.timestamp_log[2].?.query);
    enc = rig.encoder();
    timedPass(enc, view, &writes(set, 3, undefined_index));
    try t.expect(submit(&rig, enc));
    try t.expectEqual(@as(u32, 4), fake.seen.query_resets);
    try t.expectEqual(@as(u32, 4), gpu.log.timestamp_writes);
    try t.expectEqual(@as(usize, 0), rig.errorCount());
    port.wgpuQuerySetRelease(set);
    port.wgpuTextureViewRelease(view);
    port.wgpuTextureRelease(tex);
    try rig.deinit();
}

test "resolve zero-fills the queries nothing wrote earlier in the command buffer, so a copy never waits for them" {
    var rig: Rig = undefined;
    try initTs(&rig, 64);
    const out = rig.buffer(resolve_usage, 256);
    rig.write(out, 0, &@as([64]u8, @splat(0xFF)));
    const tex = simple(&rig, 4, 4, rgba8, attachment);
    const view = viewOf(tex);
    const set = querySet(&rig, 5);
    const enc = rig.encoder();
    timedPass(enc, view, &writes(set, 0, 2)); // writes 0 and 2
    port.wgpuCommandEncoderResolveQuerySet(enc, set, 0, 5, out, 0);
    const fills_before = gpu.log.fills;
    try t.expect(submit(&rig, enc));
    try t.expectEqual(@as(usize, 0), rig.errorCount());
    try t.expectEqual(@as(u64, 1000), value(0, 0));
    try t.expectEqual(@as(u64, 0), value(0, 1));
    try t.expectEqual(@as(u64, 2000), value(0, 2));
    try t.expectEqual(@as(u64, 0), value(0, 3));
    try t.expectEqual(@as(u64, 0), value(0, 4));
    try t.expectEqual(@as(u32, 2), fake.seen.query_copies); // queries 0 and 2 are two runs
    try t.expectEqual(fills_before + 2, gpu.log.fills); // query 1, and queries 3 and 4 together
    port.wgpuQuerySetRelease(set);
    port.wgpuTextureViewRelease(view);
    port.wgpuTextureRelease(tex);
    port.wgpuBufferRelease(out);
    try rig.deinit();
}

test "resolving a set nothing wrote only zero-fills, and queries written by an earlier command buffer are not copied" {
    var rig: Rig = undefined;
    try initTs(&rig, 64);
    const out = rig.buffer(resolve_usage, 64);
    rig.write(out, 0, &@as([32]u8, @splat(0xFF)));
    const tex = simple(&rig, 4, 4, rgba8, attachment);
    const view = viewOf(tex);
    const set = querySet(&rig, 4);
    var enc = rig.encoder();
    port.wgpuCommandEncoderResolveQuerySet(enc, set, 0, 4, out, 0);
    try t.expect(submit(&rig, enc));
    try t.expectEqual(@as(u32, 0), fake.seen.query_copies);
    try t.expectEqual(@as(u64, 0), value(0, 3));
    // the pass is in another command buffer, so this one resolves zeros too
    enc = rig.encoder();
    timedPass(enc, view, &writes(set, 0, 1));
    try t.expect(submit(&rig, enc));
    rig.write(out, 0, &@as([32]u8, @splat(0xFF)));
    enc = rig.encoder();
    port.wgpuCommandEncoderResolveQuerySet(enc, set, 0, 2, out, 0);
    try t.expect(submit(&rig, enc));
    try t.expectEqual(@as(u32, 0), fake.seen.query_copies);
    try t.expectEqual(@as(u64, 0), value(0, 0));
    try t.expectEqual(@as(usize, 0), rig.errorCount());
    port.wgpuQuerySetRelease(set);
    port.wgpuTextureViewRelease(view);
    port.wgpuTextureRelease(tex);
    port.wgpuBufferRelease(out);
    try rig.deinit();
}

test "resolving a range starts at its first query and a zero count records nothing" {
    var rig: Rig = undefined;
    try initTs(&rig, 64);
    const out = rig.buffer(resolve_usage, 64);
    const tex = simple(&rig, 4, 4, rgba8, attachment);
    const view = viewOf(tex);
    const set = querySet(&rig, 6);
    const enc = rig.encoder();
    timedPass(enc, view, &writes(set, 2, 3));
    port.wgpuCommandEncoderResolveQuerySet(enc, set, 3, 3, out, 0); // queries 3 (written), 4 and 5
    port.wgpuCommandEncoderResolveQuerySet(enc, set, 6, 0, out, 0); // empty, at the end
    try t.expect(submit(&rig, enc));
    try t.expectEqual(@as(usize, 0), rig.errorCount());
    try t.expectEqual(@as(u32, 1), fake.seen.query_copies);
    try t.expectEqual(@as(u32, 1), fake.seen.last_copy_queries);
    try t.expectEqual(@as(u64, 2000), value(0, 0));
    try t.expectEqual(@as(u64, 0), value(0, 1));
    port.wgpuQuerySetRelease(set);
    port.wgpuTextureViewRelease(view);
    port.wgpuTextureRelease(tex);
    port.wgpuBufferRelease(out);
    try rig.deinit();
}

test "the port copies a timestamp as the driver wrote it, valid bits only" {
    var rig: Rig = undefined;
    try initTsWith(&rig, 36, .{ .timestamp_step = (@as(u64, 1) << 36) + 7 });
    const out = rig.buffer(resolve_usage, 64);
    const tex = simple(&rig, 4, 4, rgba8, attachment);
    const view = viewOf(tex);
    const set = querySet(&rig, 2);
    const enc = rig.encoder();
    timedPass(enc, view, &writes(set, 0, 1));
    port.wgpuCommandEncoderResolveQuerySet(enc, set, 0, 2, out, 0);
    try t.expect(submit(&rig, enc));
    try t.expectEqual(@as(u64, 7), value(0, 0)); // the fake truncates to the family's bits, as hardware does
    port.wgpuQuerySetRelease(set);
    port.wgpuTextureViewRelease(view);
    port.wgpuTextureRelease(tex);
    port.wgpuBufferRelease(out);
    try rig.deinit();
}

test "the command buffer keeps its query set alive, and a destroyed set is refused at submit" {
    var rig: Rig = undefined;
    try initTs(&rig, 64);
    const tex = simple(&rig, 4, 4, rgba8, attachment);
    const view = viewOf(tex);
    var set = querySet(&rig, 2);
    var enc = rig.encoder();
    timedPass(enc, view, &writes(set, 0, 1));
    port.wgpuQuerySetRelease(set); // the encoder's command stream still holds it
    try t.expectEqual(@as(i32, 1), fake.seen.live_query_pools);
    try t.expect(submit(&rig, enc));
    _ = port.wgpuDevicePoll(rig.dev, 1, null);
    try t.expectEqual(@as(i32, 0), fake.seen.live_query_pools); // dropped when the submission retired

    set = querySet(&rig, 2);
    enc = rig.encoder();
    timedPass(enc, view, &writes(set, 0, 1));
    port.wgpuQuerySetDestroy(set);
    const before = fake.seen.submits;
    try t.expect(!submit(&rig, enc));
    try t.expectEqualStrings("In wgpuQueueSubmit: a render pass writes timestamps, but the query set was destroyed", rig.lastError());
    try t.expectEqual(before, fake.seen.submits);
    port.wgpuQuerySetRelease(set);
    port.wgpuTextureViewRelease(view);
    port.wgpuTextureRelease(tex);
    try rig.deinit();
}

test "a set destroyed while its submission is in flight keeps its pool until the GPU is done" {
    var rig: Rig = undefined;
    try initTsWith(&rig, 64, .{ .auto_complete = false });
    const tex = simple(&rig, 4, 4, rgba8, attachment);
    const view = viewOf(tex);
    const set = querySet(&rig, 2);
    const enc = rig.encoder();
    timedPass(enc, view, &writes(set, 0, 1));
    try t.expect(submit(&rig, enc));
    port.wgpuQuerySetDestroy(set);
    try t.expectEqual(@as(i32, 1), fake.seen.live_query_pools);
    fake.config.counter_value = fake.seen.last_signal;
    _ = port.wgpuDevicePoll(rig.dev, 1, null);
    port.wgpuQuerySetRelease(set);
    try t.expectEqual(@as(i32, 0), fake.seen.live_query_pools);
    port.wgpuTextureViewRelease(view);
    port.wgpuTextureRelease(tex);
    try rig.deinit();
}

test "resolve is a transfer write: later reads and writes of the buffer are barriered like a copy destination" {
    var rig: Rig = undefined;
    try initTs(&rig, 64);
    const out = rig.buffer(resolve_usage, 64);
    const copy_to = rig.buffer(c.WGPUBufferUsage_CopySrc | c.WGPUBufferUsage_CopyDst, 64);
    const tex = simple(&rig, 4, 4, rgba8, attachment);
    const view = viewOf(tex);
    const set = querySet(&rig, 2);
    var enc = rig.encoder();
    timedPass(enc, view, &writes(set, 0, 1));
    port.wgpuCommandEncoderResolveQuerySet(enc, set, 0, 2, out, 0);
    port.wgpuCommandEncoderCopyBufferToBuffer(enc, out, 0, copy_to, 0, 16); // reads what resolve wrote
    try t.expect(submit(&rig, enc));
    try t.expectEqual(@as(u64, 1000), std.mem.readInt(u64, gpu.bufferContents(1).?[0..8], .little));
    try t.expectEqual(@as(usize, 0), rig.errorCount());
    // the copy's barrier waits for the resolve's transfer write
    const transfer: u64 = vc.VK_PIPELINE_STAGE_2_ALL_TRANSFER_BIT;
    try t.expectEqual(transfer, fake.seen.last_barrier_src_stage);
    try t.expectEqual(@as(u64, vc.VK_ACCESS_2_TRANSFER_WRITE_BIT), fake.seen.last_barrier_src_access);
    try t.expectEqual(transfer, fake.seen.last_barrier_dst_stage);
    try t.expectEqual(@as(u64, vc.VK_ACCESS_2_TRANSFER_READ_BIT), fake.seen.last_barrier_dst_access);
    enc = rig.encoder();
    port.wgpuCommandEncoderResolveQuerySet(enc, set, 0, 2, out, 0); // writes again after the read
    try t.expect(submit(&rig, enc));
    // the second resolve waits for the copy's read and the first resolve's write
    try t.expectEqual(transfer, fake.seen.last_barrier_src_stage);
    try t.expectEqual(@as(u64, vc.VK_ACCESS_2_TRANSFER_WRITE_BIT), fake.seen.last_barrier_src_access);
    try t.expectEqual(@as(u64, vc.VK_ACCESS_2_TRANSFER_WRITE_BIT), fake.seen.last_barrier_dst_access);
    port.wgpuQuerySetRelease(set);
    port.wgpuTextureViewRelease(view);
    port.wgpuTextureRelease(tex);
    port.wgpuBufferRelease(out);
    port.wgpuBufferRelease(copy_to);
    try rig.deinit();
}

// ---------------------------------------------------------------- validation

test "timestamp writes rules are reported at finish" {
    var rig: Rig = undefined;
    try initTs(&rig, 64);
    const tex = simple(&rig, 4, 4, rgba8, attachment);
    const view = viewOf(tex);
    const set = querySet(&rig, 4);
    const other = querySet(&rig, 4);
    port.wgpuQuerySetDestroy(other);
    const Rule = struct { tw: c.WGPUPassTimestampWrites, message: []const u8 };
    const rules = [_]Rule{
        .{ .tw = .{}, .message = "In wgpuCommandEncoderFinish: the timestamp writes name no query set" },
        .{ .tw = writes(set, undefined_index, undefined_index), .message = "In wgpuCommandEncoderFinish: the timestamp writes give neither a beginning nor an end index" },
        .{ .tw = writes(set, 4, 1), .message = "In wgpuCommandEncoderFinish: the beginning index 4 is not below the query set's 4 queries" },
        .{ .tw = writes(set, 0, 9), .message = "In wgpuCommandEncoderFinish: the end index 9 is not below the query set's 4 queries" },
        .{ .tw = writes(set, 2, 2), .message = "In wgpuCommandEncoderFinish: the beginning and the end index are both 2" },
        .{ .tw = writes(other, 0, 1), .message = "In wgpuCommandEncoderFinish: the timestamp writes' query set: the query set was destroyed" },
    };
    for (rules) |rule| {
        const enc = rig.encoder();
        timedPass(enc, view, &rule.tw);
        try t.expectEqualStrings(rule.message, finishError(&rig, enc));
    }
    port.wgpuQuerySetRelease(other);
    port.wgpuQuerySetRelease(set);
    port.wgpuTextureViewRelease(view);
    port.wgpuTextureRelease(tex);
    try rig.deinit();
}

test "a pass on a query set of another device is refused" {
    var rig: Rig = undefined;
    try initTs(&rig, 64);
    const foreign = querySet(&rig, 2);
    const tex = simple(&rig, 4, 4, rgba8, attachment);
    const view = viewOf(tex);
    // a second device of the same adapter
    var second: dt.DeviceResult = .{};
    var desc = second.descriptor(c.WGPUCallbackMode_AllowProcessEvents);
    desc.requiredFeatureCount = 1;
    desc.requiredFeatures = &timestamp_feature;
    _ = port.wgpuAdapterRequestDevice(rig.adapter, &desc, second.info(c.WGPUCallbackMode_AllowProcessEvents));
    rig.pump();
    try dt.eq(c.WGPURequestDeviceStatus_Success, second.status);
    const enc = port.wgpuDeviceCreateCommandEncoder(second.device, null);
    timedPass(enc, view, &writes(foreign, 0, 1));
    const before = second.errors;
    const cb = port.wgpuCommandEncoderFinish(enc, null);
    port.wgpuCommandBufferRelease(cb);
    port.wgpuCommandEncoderRelease(enc);
    try t.expectEqual(before + 1, second.errors);
    try t.expectEqualStrings("In wgpuCommandEncoderFinish: the timestamp writes' query set belongs to another device than the encoder", second.error_text[0..second.error_len]);
    port.wgpuDeviceRelease(second.device);
    port.wgpuQuerySetRelease(foreign);
    port.wgpuTextureViewRelease(view);
    port.wgpuTextureRelease(tex);
    try rig.deinit();
}

test "resolveQuerySet rules are reported at finish" {
    var rig: Rig = undefined;
    try initTs(&rig, 64);
    const set = querySet(&rig, 4);
    const out = rig.buffer(resolve_usage, 512);
    const plain = rig.buffer(c.WGPUBufferUsage_CopyDst, 512);
    const gone = rig.buffer(resolve_usage, 512);
    port.wgpuBufferDestroy(gone);
    const dead = querySet(&rig, 4);
    port.wgpuQuerySetDestroy(dead);
    const Rule = struct { set: c.WGPUQuerySet, first: u32, count: u32, dst: c.WGPUBuffer, offset: u64, message: []const u8, validating_only: bool = false };
    const rules = [_]Rule{
        .{ .set = dead, .first = 0, .count = 1, .dst = out, .offset = 0, .message = "In wgpuCommandEncoderFinish: the query set was destroyed" },
        .{ .set = set, .first = 0, .count = 1, .dst = gone, .offset = 0, .message = "In wgpuCommandEncoderFinish: the destination: the buffer was destroyed" },
        .{ .set = set, .first = 5, .count = 0, .dst = out, .offset = 0, .message = "In wgpuCommandEncoderFinish: the queries 5 to 5 are not inside the query set's 4 queries" },
        .{ .set = set, .first = 2, .count = 3, .dst = out, .offset = 0, .message = "In wgpuCommandEncoderFinish: the queries 2 to 5 are not inside the query set's 4 queries" },
        .{ .set = set, .first = 0, .count = 1, .dst = plain, .offset = 0, .message = "In wgpuCommandEncoderFinish: the destination buffer lacks the QUERY_RESOLVE usage", .validating_only = true },
        .{ .set = set, .first = 0, .count = 1, .dst = out, .offset = 8, .message = "In wgpuCommandEncoderFinish: the destination offset 8 is not a multiple of 256", .validating_only = true },
        .{ .set = set, .first = 0, .count = 4, .dst = out, .offset = 512, .message = "In wgpuCommandEncoderFinish: the 32 bytes of results at offset 512 run past the destination buffer's 512 bytes", .validating_only = true },
    };
    for (rules) |rule| {
        if (rule.validating_only and !errors.validation) continue;
        const enc = rig.encoder();
        port.wgpuCommandEncoderResolveQuerySet(enc, rule.set, rule.first, rule.count, rule.dst, rule.offset);
        try t.expectEqualStrings(rule.message, finishError(&rig, enc));
    }
    port.wgpuQuerySetRelease(dead);
    port.wgpuQuerySetRelease(set);
    port.wgpuBufferRelease(out);
    port.wgpuBufferRelease(plain);
    port.wgpuBufferRelease(gone);
    try rig.deinit();
}

test "a resolve inside an open pass fails the encoder like any other command" {
    var rig: Rig = undefined;
    try initTs(&rig, 64);
    const set = querySet(&rig, 2);
    const out = rig.buffer(resolve_usage, 64);
    const tex = simple(&rig, 4, 4, rgba8, attachment);
    const view = viewOf(tex);
    const enc = rig.encoder();
    const att: c.WGPURenderPassColorAttachment = .{ .view = view, .depthSlice = tt.undefined_u32, .loadOp = c.WGPULoadOp_Clear, .storeOp = c.WGPUStoreOp_Store };
    const d: c.WGPURenderPassDescriptor = .{ .colorAttachmentCount = 1, .colorAttachments = &att };
    const pass = port.wgpuCommandEncoderBeginRenderPass(enc, &d);
    port.wgpuCommandEncoderResolveQuerySet(enc, set, 0, 1, out, 0);
    port.wgpuRenderPassEncoderEnd(pass);
    port.wgpuRenderPassEncoderRelease(pass);
    try t.expectEqualStrings("In wgpuCommandEncoderFinish: wgpuCommandEncoderResolveQuerySet: the encoder is locked by a render pass that has not ended", finishError(&rig, enc));
    port.wgpuQuerySetRelease(set);
    port.wgpuBufferRelease(out);
    port.wgpuTextureViewRelease(view);
    port.wgpuTextureRelease(tex);
    try rig.deinit();
}

// ---------------------------------------------------------------- compute-pass timestamp writes

/// Begins a compute pass that writes `tw` (null: none); the caller ends it.
fn computePass(enc: c.WGPUCommandEncoder, tw: ?*const c.WGPUPassTimestampWrites) c.WGPUComputePassEncoder {
    const d: c.WGPUComputePassDescriptor = .{ .timestampWrites = tw };
    return port.wgpuCommandEncoderBeginComputePass(enc, &d);
}

fn endCompute(pass: c.WGPUComputePassEncoder) void {
    port.wgpuComputePassEncoderEnd(pass);
    port.wgpuComputePassEncoderRelease(pass);
}

test "a compute pass's timestamps are written around it in a reset pool, and resolve copies them" {
    var rig: Rig = undefined;
    try initTs(&rig, 64);
    const out = rig.buffer(resolve_usage, 256);
    const set = querySet(&rig, 4);
    const enc = rig.encoder();
    endCompute(computePass(enc, &writes(set, 2, 3)));
    port.wgpuCommandEncoderResolveQuerySet(enc, set, 2, 2, out, 0);
    try t.expect(submit(&rig, enc));
    try t.expectEqual(@as(usize, 0), rig.errorCount());
    try t.expectEqual(@as(u32, 1), fake.seen.query_resets);
    try t.expectEqual(@as(u32, 2), gpu.log.timestamp_writes);
    try t.expectEqual(@as(u32, 2), gpu.log.timestamp_log[0].?.query);
    try t.expectEqual(@as(u32, 3), gpu.log.timestamp_log[1].?.query);
    try t.expectEqual(@as(u64, 1000), value(0, 0));
    try t.expectEqual(@as(u64, 2000), value(0, 1));
    try t.expectEqual(@as(u32, 0), gpu.log.violations);
    port.wgpuQuerySetRelease(set);
    port.wgpuBufferRelease(out);
    try rig.deinit();
}

test "a compute pass's timestamp writes follow a render pass's rules, at finish and at submit" {
    var rig: Rig = undefined;
    try initTs(&rig, 64);
    const set = querySet(&rig, 4);
    const gone = querySet(&rig, 4);
    port.wgpuQuerySetDestroy(gone);
    const Rule = struct { tw: c.WGPUPassTimestampWrites, message: []const u8 };
    const rules = [_]Rule{
        .{ .tw = .{}, .message = "In wgpuCommandEncoderFinish: the timestamp writes name no query set" },
        .{ .tw = writes(set, 1, 1), .message = "In wgpuCommandEncoderFinish: the beginning and the end index are both 1" },
        .{ .tw = writes(set, 0, 4), .message = "In wgpuCommandEncoderFinish: the end index 4 is not below the query set's 4 queries" },
        .{ .tw = writes(gone, 0, 1), .message = "In wgpuCommandEncoderFinish: the timestamp writes' query set: the query set was destroyed" },
    };
    for (rules) |rule| {
        const enc = rig.encoder();
        endCompute(computePass(enc, &rule.tw));
        try t.expectEqualStrings(rule.message, finishError(&rig, enc));
    }
    const enc = rig.encoder();
    endCompute(computePass(enc, &writes(set, 0, 1)));
    port.wgpuQuerySetDestroy(set);
    try t.expect(!submit(&rig, enc));
    try t.expectEqualStrings("In wgpuQueueSubmit: a compute pass writes timestamps, but the query set was destroyed", rig.lastError());
    port.wgpuQuerySetRelease(gone);
    port.wgpuQuerySetRelease(set);
    try rig.deinit();
}

// ---------------------------------------------------------------- timestamps inside passes

const ext = port.ext;
const inside_features = [_]c.WGPUFeatureName{ c.WGPUFeatureName_TimestampQuery, @backingInt(adapter_mod.Feature.timestamp_query_inside_passes) };
/// The port does not report `timestamp_query_inside_passes` on Android (`adapter.featuresFor`).
const android = @import("builtin").target.abi.isAndroid();

/// A rig whose device was requested with `timestamp_query` and `timestamp_query_inside_passes`.
fn initInside(rig: *Rig) !void {
    if (android) return error.SkipZigTest; // the port does not report the feature there
    devices[0] = tsDevice(64);
    try rig.initWith(.{ .devices = &devices }, std.heap.page_allocator, true, &inside_features);
}

/// Begins a render pass over `view` that writes `tw` (null: none); the caller ends it.
fn renderPass(enc: c.WGPUCommandEncoder, view: c.WGPUTextureView, tw: ?*const c.WGPUPassTimestampWrites) c.WGPURenderPassEncoder {
    const att: c.WGPURenderPassColorAttachment = .{ .view = view, .depthSlice = tt.undefined_u32, .loadOp = c.WGPULoadOp_Clear, .storeOp = c.WGPUStoreOp_Store };
    const d: c.WGPURenderPassDescriptor = .{ .colorAttachmentCount = 1, .colorAttachments = &att, .timestampWrites = tw };
    return port.wgpuCommandEncoderBeginRenderPass(enc, &d);
}

fn endRender(pass: c.WGPURenderPassEncoder) void {
    port.wgpuRenderPassEncoderEnd(pass);
    port.wgpuRenderPassEncoderRelease(pass);
}

test "timestamp_query_inside_passes comes with timestamp_query, except on Android" {
    var d: vk_adapter.Description = .{};
    try t.expect(!vk_adapter.featuresFor(&d).contains(.timestamp_query_inside_passes));
    d.limits.timestampComputeAndGraphics = 1;
    d.limits.timestampPeriod = 1;
    try t.expectEqual(!android, vk_adapter.featuresFor(&d).contains(.timestamp_query_inside_passes));
    if (android) return;
    var rig: Rig = undefined;
    try initInside(&rig);
    try t.expectEqual(@as(u32, 1), port.wgpuDeviceHasFeature(rig.dev, @backingInt(adapter_mod.Feature.timestamp_query_inside_passes)));
    try rig.deinit();
}

test "timestamps written inside a render pass are reset before it begins, so it stays one vkCmdBeginRendering" {
    var rig: Rig = undefined;
    try initInside(&rig);
    const out = rig.buffer(resolve_usage, 256);
    const tex = simple(&rig, 4, 4, rgba8, attachment);
    const view = viewOf(tex);
    const set = querySet(&rig, 6);
    const enc = rig.encoder();
    const pass = renderPass(enc, view, &writes(set, 0, 1));
    ext.renderPassWriteTimestamp(pass, set, 2);
    ext.renderPassWriteTimestamp(pass, set, 3);
    ext.renderPassWriteTimestamp(pass, set, 5);
    endRender(pass);
    port.wgpuCommandEncoderResolveQuerySet(enc, set, 0, 6, out, 0);
    try t.expect(submit(&rig, enc));
    try t.expectEqual(@as(usize, 0), rig.errorCount());
    try t.expectEqual(@as(u32, 0), gpu.log.violations); // a reset inside the pass would be one
    try t.expectEqual(@as(u32, 1), gpu.log.passes);
    // 0 to 3 in one reset, 5 in another; then the writes in the order the GPU reaches them
    try t.expectEqual(@as(u32, 2), fake.seen.query_resets);
    const order = [_]u32{ 0, 2, 3, 5, 1 };
    for (order, 0..) |q, i| try t.expectEqual(q, gpu.log.timestamp_log[i].?.query);
    try t.expectEqual(@as(u64, 1000), value(0, 0));
    try t.expectEqual(@as(u64, 5000), value(0, 1));
    try t.expectEqual(@as(u64, 2000), value(0, 2));
    try t.expectEqual(@as(u64, 3000), value(0, 3));
    try t.expectEqual(@as(u64, 0), value(0, 4)); // nothing wrote it: zero-filled
    try t.expectEqual(@as(u64, 4000), value(0, 5));
    port.wgpuQuerySetRelease(set);
    port.wgpuTextureViewRelease(view);
    port.wgpuTextureRelease(tex);
    port.wgpuBufferRelease(out);
    try rig.deinit();
}

test "timestamps written inside a compute pass are reset at its start, and two passes may write the same query" {
    var rig: Rig = undefined;
    try initInside(&rig);
    const out = rig.buffer(resolve_usage, 256);
    const set = querySet(&rig, 2);
    const enc = rig.encoder();
    for (0..2) |_| {
        const pass = computePass(enc, null);
        ext.computePassWriteTimestamp(pass, set, 0);
        ext.computePassWriteTimestamp(pass, set, 1);
        endCompute(pass);
    }
    port.wgpuCommandEncoderResolveQuerySet(enc, set, 0, 2, out, 0);
    try t.expect(submit(&rig, enc));
    try t.expectEqual(@as(usize, 0), rig.errorCount());
    try t.expectEqual(@as(u32, 0), gpu.log.violations);
    try t.expectEqual(@as(u32, 2), fake.seen.query_resets);
    try t.expectEqual(@as(u32, 4), gpu.log.timestamp_writes);
    try t.expectEqual(@as(u64, 3000), value(0, 0)); // the second pass's
    try t.expectEqual(@as(u64, 4000), value(0, 1));
    port.wgpuQuerySetRelease(set);
    port.wgpuBufferRelease(out);
    try rig.deinit();
}

test "a timestamp inside a pass needs timestamp_query_inside_passes on the device and stops before the driver without it" {
    var rig: Rig = undefined;
    try initTs(&rig, 64);
    const tex = simple(&rig, 4, 4, rgba8, attachment);
    const view = viewOf(tex);
    const set = querySet(&rig, 2);
    const enc = rig.encoder();
    const pass = renderPass(enc, view, null);
    ext.renderPassWriteTimestamp(pass, set, 0);
    if (errors.validation) {
        try t.expectEqualStrings("In wgzRenderPassWriteTimestamp: the device was not created with the feature timestamp_query_inside_passes", rig.lastError());
    } else try t.expectEqual(@as(usize, 0), rig.errorCount());
    endRender(pass);
    const cpass = computePass(enc, null);
    ext.computePassWriteTimestamp(cpass, set, 1);
    if (errors.validation) try t.expectEqualStrings("In wgzComputePassWriteTimestamp: the device was not created with the feature timestamp_query_inside_passes", rig.lastError());
    endCompute(cpass);
    const errs = rig.errorCount();
    try t.expect(submit(&rig, enc));
    try t.expectEqual(errs, rig.errorCount());
    try t.expectEqual(@as(u32, 0), gpu.log.timestamp_writes);
    try t.expectEqual(@as(u32, 0), fake.seen.query_resets);
    try t.expectEqual(@as(u32, 0), gpu.log.violations);
    port.wgpuQuerySetRelease(set);
    port.wgpuTextureViewRelease(view);
    port.wgpuTextureRelease(tex);
    try rig.deinit();
}

test "timestamps inside a pass: each query once per pass, in range, of a live set, in a live pass" {
    var rig: Rig = undefined;
    try initInside(&rig);
    const tex = simple(&rig, 4, 4, rgba8, attachment);
    const view = viewOf(tex);
    const set = querySet(&rig, 4);
    const gone = querySet(&rig, 4);
    port.wgpuQuerySetDestroy(gone);
    const Case = struct { tw: ?c.WGPUPassTimestampWrites = null, first: u32, second: ?u32 = null, set: c.WGPUQuerySet, message: []const u8 };
    const cases = [_]Case{
        .{ .first = 4, .set = set, .message = "In wgpuCommandEncoderFinish: wgzRenderPassWriteTimestamp: the index 4 is not below the query set's 4 queries" },
        .{ .tw = writes(set, 0, 1), .first = 1, .set = set, .message = "In wgpuCommandEncoderFinish: wgzRenderPassWriteTimestamp: the pass already writes a timestamp into query 1" },
        .{ .first = 2, .second = 2, .set = set, .message = "In wgpuCommandEncoderFinish: wgzRenderPassWriteTimestamp: the pass already writes a timestamp into query 2" },
        .{ .first = 0, .set = gone, .message = "In wgpuCommandEncoderFinish: wgzRenderPassWriteTimestamp: the query set was destroyed" },
    };
    for (cases) |case| {
        const enc = rig.encoder();
        const pass = renderPass(enc, view, if (case.tw) |*w| w else null);
        ext.renderPassWriteTimestamp(pass, case.set, case.first);
        if (case.second) |s| ext.renderPassWriteTimestamp(pass, case.set, s);
        endRender(pass);
        try t.expectEqualStrings(case.message, finishError(&rig, enc));
    }
    var enc = rig.encoder();
    const pass = renderPass(enc, view, null);
    port.wgpuRenderPassEncoderEnd(pass);
    ext.renderPassWriteTimestamp(pass, set, 0);
    port.wgpuRenderPassEncoderRelease(pass);
    try t.expectEqualStrings("In wgpuCommandEncoderFinish: wgzRenderPassWriteTimestamp: the pass has already ended", finishError(&rig, enc));
    enc = rig.encoder();
    const cpass = computePass(enc, null);
    ext.computePassWriteTimestamp(cpass, set, 3);
    ext.computePassWriteTimestamp(cpass, set, 3);
    endCompute(cpass);
    try t.expectEqualStrings("In wgpuCommandEncoderFinish: wgzComputePassWriteTimestamp: the pass already writes a timestamp into query 3", finishError(&rig, enc));
    // a set destroyed after the pass recorded it is refused at submit
    const late = querySet(&rig, 1);
    enc = rig.encoder();
    const lpass = computePass(enc, null);
    ext.computePassWriteTimestamp(lpass, late, 0);
    endCompute(lpass);
    port.wgpuQuerySetDestroy(late);
    try t.expect(!submit(&rig, enc));
    try t.expectEqualStrings("In wgpuQueueSubmit: a pass writes a timestamp, but the query set was destroyed", rig.lastError());
    port.wgpuQuerySetRelease(late);
    port.wgpuQuerySetRelease(gone);
    port.wgpuQuerySetRelease(set);
    port.wgpuTextureViewRelease(view);
    port.wgpuTextureRelease(tex);
    try rig.deinit();
}

test "a device asked only for timestamp_query_inside_passes has timestamp_query too, and makes timestamp sets" {
    var rig: Rig = undefined;
    if (android) return error.SkipZigTest; // the port does not report the feature there
    devices[0] = tsDevice(64);
    // The feature needs the sets to write into, as in Dawn and wgpu.
    try rig.initWith(.{ .devices = &devices }, std.heap.page_allocator, true, &.{@backingInt(adapter_mod.Feature.timestamp_query_inside_passes)});
    try t.expectEqual(@as(u32, 1), port.wgpuDeviceHasFeature(rig.dev, c.WGPUFeatureName_TimestampQuery));
    const set = querySet(&rig, 2);
    try t.expectEqual(@as(usize, 0), rig.errorCount());
    port.wgpuQuerySetRelease(set);
    try rig.deinit();
}

test "a timestamp inside a pass goes only into a timestamp set, in every build" {
    var rig: Rig = undefined;
    try initInside(&rig);
    const tex = simple(&rig, 4, 4, rgba8, attachment);
    const view = viewOf(tex);
    const d: c.WGPUQuerySetDescriptor = .{ .type = c.WGPUQueryType_Occlusion, .count = 2 };
    const occlusion = port.wgpuDeviceCreateQuerySet(rig.dev, &d);
    const enc = rig.encoder();
    const pass = renderPass(enc, view, null);
    ext.renderPassWriteTimestamp(pass, occlusion, 0);
    endRender(pass);
    try t.expectEqualStrings("In wgpuCommandEncoderFinish: wgzRenderPassWriteTimestamp: the query set is not a timestamp set", finishError(&rig, enc));
    const enc2 = rig.encoder();
    const cpass = computePass(enc2, null);
    ext.computePassWriteTimestamp(cpass, occlusion, 1);
    endCompute(cpass);
    try t.expectEqualStrings("In wgpuCommandEncoderFinish: wgzComputePassWriteTimestamp: the query set is not a timestamp set", finishError(&rig, enc2));
    try t.expectEqual(@as(u32, 0), gpu.log.timestamp_writes);
    try t.expectEqual(@as(u32, 0), gpu.log.violations);
    port.wgpuQuerySetRelease(occlusion);
    port.wgpuTextureViewRelease(view);
    port.wgpuTextureRelease(tex);
    try rig.deinit();
}

test "a host allocation that fails while a pass notes a timestamp inside it fails the encoder and leaks nothing" {
    var failing: bt.FailOnce = .{ .backing = t.allocator, .fail_at = std.math.maxInt(usize) };
    devices[0] = tsDevice(64);
    var rig: Rig = undefined;
    try rig.initWith(.{ .devices = &devices }, failing.allocator(), true, &inside_features);
    const set = querySet(&rig, @import("../query.zig").max_count);
    var out_of_memory: usize = 0;
    var j: usize = 0;
    while (true) : (j += 1) {
        const enc = rig.encoder();
        failing.failed = false;
        failing.fail_at = failing.index + j;
        if (port.wgpuCommandEncoderBeginComputePass(enc, null)) |pass| {
            // the set's flags and then a growing list of the pass's queries ask the host for room
            var q: u32 = 0;
            while (q < 512) : (q += 1) ext.computePassWriteTimestamp(pass, set, q);
            endCompute(pass);
        }
        if (port.wgpuCommandEncoderFinish(enc, null)) |cb| port.wgpuCommandBufferRelease(cb);
        port.wgpuCommandEncoderRelease(enc);
        failing.fail_at = std.math.maxInt(usize);
        if (!failing.failed) break;
        out_of_memory += 1;
        try t.expect(j < 400);
    }
    try t.expect(out_of_memory > 1);
    port.wgpuQuerySetRelease(set);
    try rig.deinit();
}
