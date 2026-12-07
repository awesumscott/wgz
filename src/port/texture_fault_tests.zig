//! Failure sweeps over the texture paths, the fault tests of the staging a queue write allocates before it can fail, and the
//! deterministic interleaving tests of `destroy`/`unmap` against `mapAsync`.
const std = @import("std");
const c = @import("c");
const vk = @import("vk.zig");
const object = @import("object.zig");
const errors = @import("errors.zig");
const instance_mod = @import("instance.zig");
const fake = @import("vulkan/fake_vk.zig");
const gpu = @import("fake/gpu.zig");
const dt = @import("driver_tests.zig");
const bt = @import("buffer_tests.zig");
const tt = @import("texture_tests.zig");
const port = @import("port.zig");

const t = std.testing;
const vc = vk.c;
const Rig = bt.Rig;
const process = c.WGPUCallbackMode_AllowProcessEvents;

const rgba8 = tt.rgba8;
const copy_src = tt.copy_src;
const copy_dst = tt.copy_dst;
const attachment = tt.attachment;
const buf_src = tt.buf_src;
const buf_dst = tt.buf_dst;
const map_read = tt.map_read;
const undefined_u32 = tt.undefined_u32;

// ---------------------------------------------------------------- sweeps

/// Everything slice c1 does with textures, once; every call may fail and nothing may leak or crash.
pub fn scenario(parent: std.mem.Allocator, cfg: fake.Config) !void {
    var config = cfg;
    config.devices = &.{bt.discrete()};
    fake.reset(config);
    const inst = try instance_mod.Instance.create(parent, false, .{ .fake = fake.getter() }, false);
    defer inst.releasePublic();
    var ar: dt.AdapterResult = .{};
    _ = inst.requestAdapter(null, ar.info(process));
    inst.processEvents();
    if (ar.status != c.WGPURequestAdapterStatus_Success) return;
    const adapter = ar.adapterPtr();
    defer object.release(adapter);
    var dr: dt.DeviceResult = .{};
    const desc = dr.descriptor(process);
    _ = adapter.requestDevice(&desc, dr.info(process));
    inst.processEvents();
    if (dr.status != c.WGPURequestDeviceStatus_Success) return;
    const device = dr.devicePtr();
    defer device.releasePublic();
    const dev = object.handleOf(c.WGPUDevice, device);
    const queue = port.wgpuDeviceGetQueue(dev);
    defer port.wgpuQueueRelease(queue);

    var d = tt.desc2d(4, 4, rgba8, copy_src | copy_dst | attachment);
    d.size.depthOrArrayLayers = 2;
    const a = port.wgpuDeviceCreateTexture(dev, &d) orelse return;
    defer port.wgpuTextureRelease(a);
    const b = port.wgpuDeviceCreateTexture(dev, &tt.desc2d(4, 4, c.WGPUTextureFormat_Depth16Unorm, copy_src | copy_dst)) orelse return;
    defer port.wgpuTextureRelease(b);
    const v = port.wgpuTextureCreateView(a, &.{ .dimension = c.WGPUTextureViewDimension_2D, .mipLevelCount = 1, .arrayLayerCount = 1, .baseArrayLayer = 1 }) orelse return;
    defer port.wgpuTextureViewRelease(v);
    const buf_d: c.WGPUBufferDescriptor = .{ .usage = buf_dst | map_read, .size = 1024 };
    const out = port.wgpuDeviceCreateBuffer(dev, &buf_d) orelse return;
    defer port.wgpuBufferRelease(out);
    const in_d: c.WGPUBufferDescriptor = .{ .usage = buf_src | buf_dst, .size = 1024 };
    const input = port.wgpuDeviceCreateBuffer(dev, &in_d) orelse return;
    defer port.wgpuBufferRelease(input);

    var data: [64]u8 = undefined;
    for (&data, 0..) |*x, i| x.* = @truncate(i);
    const ta = tt.copyTex(a, 0, 0, 0, 0);
    port.wgpuQueueWriteTexture(queue, &ta, &data, data.len, &tt.layout(0, 16, 4), &tt.extent(4, 4, 1));
    const enc = port.wgpuDeviceCreateCommandEncoder(dev, null) orelse return;
    defer port.wgpuCommandEncoderRelease(enc);
    const att: c.WGPURenderPassColorAttachment = .{ .view = v, .depthSlice = undefined_u32, .loadOp = c.WGPULoadOp_Clear, .storeOp = c.WGPUStoreOp_Discard, .clearValue = .{ .r = 1, .g = 0.5, .b = 0.25, .a = 1 } };
    const pd: c.WGPURenderPassDescriptor = .{ .colorAttachmentCount = 1, .colorAttachments = &att };
    if (port.wgpuCommandEncoderBeginRenderPass(enc, &pd)) |pass| {
        port.wgpuRenderPassEncoderEnd(pass);
        port.wgpuRenderPassEncoderRelease(pass);
    }
    const tb = tt.copyTex(a, 0, 0, 0, 1);
    port.wgpuCommandEncoderCopyTextureToTexture(enc, &ta, &tb, &tt.extent(4, 4, 1));
    const dst = tt.copyBuf(out, 0, 256, 4);
    port.wgpuCommandEncoderCopyTextureToBuffer(enc, &ta, &dst, &tt.extent(4, 4, 1));
    const src = tt.copyBuf(input, 0, 256, 4);
    port.wgpuCommandEncoderCopyBufferToTexture(enc, &src, &ta, &tt.extent(4, 4, 1));
    if (port.wgpuCommandEncoderFinish(enc, null)) |cb| {
        defer port.wgpuCommandBufferRelease(cb);
        port.wgpuQueueSubmit(queue, 1, &[_]c.WGPUCommandBuffer{cb});
    }
    port.wgpuTextureDestroy(b);
    var rec: bt.MapRecord = .{};
    _ = port.wgpuBufferMapAsync(out, c.WGPUMapMode_Read, 0, 1024, rec.info(process));
    _ = port.wgpuDevicePoll(dev, 1, null);
    inst.processEvents();
    if (rec.status == c.WGPUMapAsyncStatus_Success) {
        _ = port.wgpuBufferGetConstMappedRange(out, 0, 1024);
        port.wgpuBufferUnmap(out);
    }
}

test "a Vulkan failure at any call of the texture paths ends cleanly and leaks nothing, whatever the call returns" {
    for ([_]vc.VkResult{ vc.VK_ERROR_OUT_OF_DEVICE_MEMORY, vc.VK_ERROR_DEVICE_LOST }) |result| {
        var k: u32 = 0;
        while (true) : (k += 1) {
            try scenario(std.heap.page_allocator, .{ .fail_at = k, .fail_result = result });
            try bt.expectNothingLive();
            if (!fake.seen.failed_a_call) break;
            try t.expect(k < 300);
        }
        try t.expect(k > 15);
    }
}

test "a host allocation failure at any point of the texture paths ends cleanly and leaks nothing" {
    var k: usize = 0;
    while (true) : (k += 1) {
        var failing: bt.FailOnce = .{ .backing = t.allocator, .fail_at = k };
        scenario(failing.allocator(), .{}) catch |e| try t.expectEqual(error.OutOfMemory, e);
        try bt.expectNothingLive();
        if (!failing.failed) break;
        try t.expect(k < 900);
    }
    try t.expect(k > 20);
}

test "once the host is out of memory for good, the texture paths still end cleanly" {
    var k: usize = 0;
    while (true) : (k += 1) {
        var failing = t.FailingAllocator.init(t.allocator, .{ .fail_index = k });
        scenario(failing.allocator(), .{}) catch |e| try t.expectEqual(error.OutOfMemory, e);
        try bt.expectNothingLive();
        if (!failing.has_induced_failure) break;
        try t.expect(k < 900);
    }
    try t.expect(k > 10);
}

// ---------------------------------------------------------------- staging freed when a later step fails

fn writeBufferOnce(rig: *Rig, buf: c.WGPUBuffer) void {
    rig.write(buf, 0, "abcdefgh");
}

fn writeTextureOnce(rig: *Rig, tex: c.WGPUTexture) void {
    tt.writeTex(rig, tt.copyTex(tex, 0, 0, 0, 0), &tt.pattern(16), tt.layout(0, 8, 2), tt.extent(2, 2, 1));
}

/// Fails each Vulkan call that `write` makes in turn, starting from an empty pending-writes buffer every time, and checks that the
/// staging buffer it made is gone after every failure and that the next attempt works.
fn sweepVulkan(comptime write: anytype, arg: anytype, rig: *Rig) !u32 {
    var k: u32 = 0;
    while (true) : (k += 1) {
        tt.poll(rig); // empties the pending writes: the write starts a command buffer of its own
        const buffers = fake.seen.live_buffers;
        fake.config.fail_at = fake.seen.counted_calls + k;
        fake.config.fail_result = vc.VK_ERROR_OUT_OF_DEVICE_MEMORY;
        write(rig, arg);
        const failed = fake.seen.failed_a_call;
        fake.config.fail_at = null;
        fake.seen.failed_a_call = false;
        if (!failed) return k;
        // nothing of the staging buffer is left, and the write reported what happened
        try t.expectEqual(buffers, fake.seen.live_buffers);
        try t.expectEqual(@as(u32, 0), gpu.log.violations);
        try t.expect(k < 50);
    }
}

test "writeBuffer frees its staging buffer when a later step fails, and the next write works" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const buf = rig.buffer(buf_dst | map_read, 16);
    const calls = try sweepVulkan(writeBufferOnce, buf, &rig);
    try t.expect(calls >= 3); // the staging buffer and its binding, then the command buffer
    try t.expect(rig.errorCount() >= 3);
    const before = rig.errorCount();
    writeBufferOnce(&rig, buf);
    try t.expectEqual(before, rig.errorCount());
    port.wgpuBufferRelease(buf);
    try rig.deinit();
}

test "writeTexture frees its staging buffer when a later step fails, and the next write works" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const tex = tt.simple(&rig, 2, 2, rgba8, copy_dst | copy_src);
    const calls = try sweepVulkan(writeTextureOnce, tex, &rig);
    try t.expect(calls >= 3);
    try t.expect(rig.errorCount() >= 3);
    const before = rig.errorCount();
    writeTextureOnce(&rig, tex);
    try t.expectEqual(before, rig.errorCount());
    tt.poll(&rig);
    try t.expectEqualSlices(u8, &tt.pattern(16), tt.pixels(0));
    port.wgpuTextureRelease(tex);
    try rig.deinit();
}

/// The same for the host allocations the write needs after its staging exists (the pending-writes reference list).
fn sweepHost(comptime write: anytype, arg: anytype, rig: *Rig, failing: *bt.FailOnce) !usize {
    var k: usize = 0;
    while (true) : (k += 1) {
        tt.poll(rig);
        const buffers = fake.seen.live_buffers;
        failing.failed = false;
        failing.fail_at = failing.index + k;
        write(rig, arg);
        failing.fail_at = std.math.maxInt(usize);
        if (!failing.failed) return k;
        try t.expectEqual(buffers, fake.seen.live_buffers);
        try t.expectEqual(@as(u32, 0), gpu.log.violations);
        try t.expect(k < 50);
    }
}

test "writeBuffer and writeTexture free their staging buffer when the host cannot take the reference to the target" {
    var failing: bt.FailOnce = .{ .backing = t.allocator, .fail_at = std.math.maxInt(usize) };
    var rig: Rig = undefined;
    try rig.initOn(.{}, failing.allocator(), false);
    const buf = rig.buffer(buf_dst | map_read, 16);
    const tex = tt.simple(&rig, 2, 2, rgba8, copy_dst | copy_src);
    const errs = rig.errorCount();
    const with_buffer = try sweepHost(writeBufferOnce, buf, &rig, &failing);
    const with_texture = try sweepHost(writeTextureOnce, tex, &rig, &failing);
    try t.expect(with_buffer >= 1 and with_texture >= 1);
    try t.expect(rig.errorCount() > errs);
    port.wgpuBufferRelease(buf);
    port.wgpuTextureRelease(tex);
    try rig.deinit();
}

// ---------------------------------------------------------------- destroy and unmap against mapAsync

/// Injects a `mapAsync` on `buffer` at the `fire_at`th time the device mutex is about to be taken, which is the only way to put a
/// map between two critical sections of one call (a second thread could do it at any time; this does it at an exact point).
const Interleave = struct {
    var device_mutex: *const object.Mutex = undefined;
    var buffer: c.WGPUBuffer = null;
    var fire_at: u32 = 0;
    var locks: u32 = 0;
    var fired: u32 = 0;
    /// Set while the injected call runs, whose own locks are not the call under test.
    var injecting = false;
    var record: bt.MapRecord = .{};

    fn hook(m: *const object.Mutex) void {
        if (m != device_mutex or injecting) return;
        locks += 1;
        if (locks != fire_at) return;
        fired += 1;
        injecting = true;
        defer injecting = false;
        _ = port.wgpuBufferMapAsync(buffer, c.WGPUMapMode_Read, 0, 8, record.info(process));
    }

    fn arm(rig: *Rig, buf: c.WGPUBuffer, at: u32) void {
        device_mutex = &rig.device.mutex;
        buffer = buf;
        fire_at = at;
        locks = 0;
        fired = 0;
        record = .{};
        object.lock_hook = hook;
    }

    fn disarm() void {
        object.lock_hook = null;
    }
};

test "destroy takes the pending map and marks the buffer destroyed in one critical section" {
    var rig: Rig = undefined;
    try rig.init(.{});
    // A map started just before the call is aborted by it, once, and nothing is left pending.
    const first = rig.buffer(map_read | buf_dst, 64);
    Interleave.arm(&rig, first, 1);
    defer Interleave.disarm();
    port.wgpuBufferDestroy(first);
    try t.expectEqual(@as(u32, 1), Interleave.fired);
    try t.expectEqual(@as(u32, 1), Interleave.locks); // one critical section: no point inside the call to start a map at
    try t.expectEqual(@as(u32, 1), Interleave.record.calls);
    try t.expectEqual(@as(c.WGPUMapAsyncStatus, c.WGPUMapAsyncStatus_Aborted), Interleave.record.status);
    rig.pump(); // the stale ready-list entry finds nothing to do
    try t.expectEqual(@as(u32, 1), Interleave.record.calls);

    // There is no second acquisition for a map to slip into.
    const second = rig.buffer(map_read | buf_dst, 64);
    Interleave.arm(&rig, second, 2);
    port.wgpuBufferDestroy(second);
    try t.expectEqual(@as(u32, 0), Interleave.fired);
    try t.expectEqual(@as(u32, 0), Interleave.record.calls);

    // After the call the buffer refuses maps: the state changed with the take.
    var late: bt.MapRecord = .{};
    Interleave.disarm();
    _ = port.wgpuBufferMapAsync(second, c.WGPUMapMode_Read, 0, 8, late.info(process));
    try t.expectEqualStrings("In wgpuBufferMapAsync: the buffer was destroyed", rig.lastError());
    rig.pump();
    try t.expectEqual(@as(c.WGPUMapAsyncStatus, c.WGPUMapAsyncStatus_Error), late.status);
    port.wgpuBufferRelease(first);
    port.wgpuBufferRelease(second);
    try rig.deinit();
}

test "unmap ends a mapping or a pending map in one critical section" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const buf = rig.buffer(map_read | buf_dst, 64);
    var mapped: bt.MapRecord = .{};
    rig.map(buf, c.WGPUMapMode_Read, 0, 8, &mapped, process);
    rig.pump();
    try t.expectEqual(@as(c.WGPUMapAsyncStatus, c.WGPUMapAsyncStatus_Success), mapped.status);
    // unmapping a mapped buffer: the map started at the first lock finds it still mapped and is refused; none slips in between
    Interleave.arm(&rig, buf, 1);
    defer Interleave.disarm();
    port.wgpuBufferUnmap(buf);
    try t.expectEqual(@as(u32, 1), Interleave.fired);
    try t.expectEqual(@as(u32, 1), Interleave.locks);
    rig.pump();
    try t.expectEqual(@as(c.WGPUMapAsyncStatus, c.WGPUMapAsyncStatus_Error), Interleave.record.status);

    // unmapping a buffer with a pending map aborts that map and no other, and the buffer then maps again
    var pending: bt.MapRecord = .{};
    Interleave.arm(&rig, buf, 2);
    rig.map(buf, c.WGPUMapMode_Read, 0, 8, &pending, process);
    Interleave.locks = 0; // count from the unmap
    port.wgpuBufferUnmap(buf);
    try t.expectEqual(@as(u32, 0), Interleave.fired); // no second acquisition to inject at
    try t.expectEqual(@as(u32, 1), Interleave.locks);
    try t.expectEqual(@as(u32, 1), pending.calls);
    try t.expectEqual(@as(c.WGPUMapAsyncStatus, c.WGPUMapAsyncStatus_Aborted), pending.status);
    Interleave.disarm();
    var again: bt.MapRecord = .{};
    rig.map(buf, c.WGPUMapMode_Read, 0, 8, &again, process);
    rig.pump();
    try t.expectEqual(@as(c.WGPUMapAsyncStatus, c.WGPUMapAsyncStatus_Success), again.status);
    port.wgpuBufferUnmap(buf);
    port.wgpuBufferRelease(buf);
    try rig.deinit();
}
