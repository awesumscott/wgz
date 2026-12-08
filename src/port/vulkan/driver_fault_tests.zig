//! The `fault` module's port faults against `fake_vk.zig`: `failDriver` raised inside the port's Vulkan calls, `hangAfterSubmit` with
//! `hangTimeoutMs`, and `failHostAlloc` on the instance allocator. The same faults reach wgz's `fault_tests.zig` on a real driver.
const std = @import("std");
const c = @import("c");
const fault = @import("fault");
const object = @import("../object.zig");
const instance_mod = @import("../instance.zig");
const fake = @import("fake_vk.zig");
const vc = @import("../vk.zig").c;
const dt = @import("driver_tests.zig");
const bt = @import("buffer_tests.zig");
const port = @import("../port.zig");

const t = std.testing;
const Rig = bt.Rig;
const process = c.WGPUCallbackMode_AllowProcessEvents;
const copy_src = c.WGPUBufferUsage_CopySrc;
const copy_dst = c.WGPUBufferUsage_CopyDst;
const map_read = c.WGPUBufferUsage_MapRead;

test "a failDriver creation fault makes an invalid buffer with an out-of-memory error, and the next creation works" {
    fault.reset();
    defer fault.reset();
    for ([_]fault.DriverFault{ .create_object, .allocate_memory }) |which| {
        var rig: Rig = undefined;
        try rig.init(.{});
        fault.failDriver(which, 0);
        const bad = rig.buffer(copy_dst, 256);
        try t.expect(fault.driverInjected());
        try t.expectEqual(object.State.invalid, object.cast(@import("../buffer.zig").Buffer, bad, "test").object.state());
        try t.expectEqual(@as(usize, 1), rig.errorCount());
        try t.expect(std.mem.indexOf(u8, rig.lastError(), "cannot create a buffer of 256 bytes") != null);
        const good = rig.buffer(copy_dst, 256);
        try t.expectEqual(@as(usize, 1), rig.errorCount());
        port.wgpuBufferRelease(good);
        port.wgpuBufferRelease(bad);
        try rig.deinit();
    }
}

test "a submit that fails with DEVICE_LOST waits for the queue, loses the device and frees everything, on both queue paths" {
    fault.reset();
    defer fault.reset();
    for (dt.queue_paths) |fallback| {
        dt.usePath(fallback);
        defer dt.usePath(null);
        var rig: Rig = undefined;
        try rig.init(.{ .auto_complete = false });
        const a = rig.buffer(copy_src | copy_dst, 256);
        const b = rig.buffer(copy_src | copy_dst, 256);
        rig.copy(a, 0, b, 0, 256); // still running on the fake GPU when the next submit fails
        fault.failDriver(.queue_submit, 0);
        rig.copy(b, 0, a, 0, 256);
        try t.expect(fault.driverInjected());
        try t.expectEqual(@as(u32, 1), fake.seen.queue_idle_waits);
        try t.expect(rig.device.isLost());
        rig.pump();
        try t.expectEqual(@as(usize, 1), rig.dev_result.lost_calls);
        var want: [128]u8 = undefined;
        try t.expectEqualStrings(try std.fmt.bufPrint(&want, "the device was lost: {s} failed with DeviceLost", .{rig.device.hal.callName(.submit)}), rig.dev_result.lost_text[0..rig.dev_result.lost_len]);
        try t.expectEqualStrings(if (fallback) "vkQueueSubmit" else "vkQueueSubmit2", rig.device.hal.callName(.submit));
        port.wgpuBufferRelease(a);
        port.wgpuBufferRelease(b);
        try rig.deinit();
        fault.reset();
    }
}

test "a hung submission makes poll(true) give up within the lowered hang timeout and lose the device; its work then retires, on both queue paths" {
    fault.reset();
    defer fault.reset();
    for (dt.queue_paths) |fallback| {
        dt.usePath(fallback);
        defer dt.usePath(null);
        var rig: Rig = undefined;
        try rig.init(.{});
        const buf = rig.buffer(copy_dst | map_read, 256);
        fault.hangTimeoutMs(5);
        fault.hangAfterSubmit(0);
        rig.write(buf, 0, &@as([16]u8, @splat(1)));
        var rec: bt.MapRecord = .{};
        rig.map(buf, c.WGPUMapMode_Read, 0, 256, &rec, process);
        try t.expect(port.wgpuDevicePoll(rig.dev, 1, null) != 0); // lost: nothing left that can finish
        // The hung serial is waited for as a value no submission signals: the timeline's largest, or past the newest fence.
        try t.expectEqual(@as(u64, if (fallback) 1 else std.math.maxInt(u64)), fake.seen.wait_value);
        try t.expectEqual(@as(u64, 5 * std.time.ns_per_ms), fake.seen.wait_timeout_ns);
        try t.expect(rig.device.isLost());
        rig.pump();
        try t.expectEqual(@as(usize, 1), rig.dev_result.lost_calls);
        try t.expectEqualStrings("the device hung: submission 1 did not complete within 5 ms", rig.dev_result.lost_text[0..rig.dev_result.lost_len]);
        try t.expectEqual(@as(u32, 1), rec.calls);
        try t.expectEqual(@as(c.WGPUMapAsyncStatus, c.WGPUMapAsyncStatus_Aborted), rec.status);
        try t.expectEqual(@as(u64, 1), rig.device.completed); // lost, what the GPU finished is read as it is again
        port.wgpuBufferRelease(buf);
        try rig.deinit();
        fault.reset();
    }
}

test "a hung submission still running is waited for with the lowered hang timeout on the 1.1 path" {
    fault.reset();
    defer fault.reset();
    dt.usePath(true);
    defer dt.usePath(null);
    var rig: Rig = undefined;
    try rig.init(.{ .auto_complete = false, .wait_result = vc.VK_TIMEOUT });
    fault.hangTimeoutMs(5);
    fault.hangAfterSubmit(0);
    dt.submitEmpty(rig.device, 1);
    try t.expect(port.wgpuDevicePoll(rig.dev, 1, null) != 0);
    try t.expectEqual(@as(u64, 1), fake.seen.wait_value); // the newest fence, the hung submission's
    try t.expectEqual(@as(u64, 5 * std.time.ns_per_ms), fake.seen.wait_timeout_ns);
    try t.expect(rig.device.isLost());
    rig.pump();
    try t.expectEqualStrings("the device hung: submission 1 did not complete within 5 ms", rig.dev_result.lost_text[0..rig.dev_result.lost_len]);
    try rig.deinit();
}

test "without a hang the lowered timeout is only the wait's bound, on both queue paths" {
    fault.reset();
    defer fault.reset();
    for (dt.queue_paths) |fallback| {
        dt.usePath(fallback);
        defer dt.usePath(null);
        var rig: Rig = undefined;
        try rig.init(.{ .auto_complete = false });
        const a = rig.buffer(copy_src | copy_dst, 256);
        const b = rig.buffer(copy_src | copy_dst, 256);
        fault.hangTimeoutMs(7);
        rig.copy(a, 0, b, 0, 256);
        try t.expect(port.wgpuDevicePoll(rig.dev, 1, null) != 0);
        try t.expectEqual(@as(u64, 1), fake.seen.wait_value);
        try t.expectEqual(@as(u64, 7 * std.time.ns_per_ms), fake.seen.wait_timeout_ns);
        try t.expect(!rig.device.isLost());
        port.wgpuBufferRelease(a);
        port.wgpuBufferRelease(b);
        try rig.deinit();
        fault.reset();
    }
}

/// A device, a buffer written, copied and read back, through the instance allocator; every step may fail. Leaks panic in the
/// instance's leak check; what the fake driver still holds fails the test.
fn hostScenario() !void {
    fake.reset(.{ .devices = &.{bt.discrete()} });
    defer bt.expectNothingLive() catch @panic("the fake driver still holds objects");
    const inst = try instance_mod.Instance.create(std.heap.page_allocator, true, fake.source(), .{});
    defer inst.releasePublic();
    var ar: dt.AdapterResult = .{};
    _ = inst.requestAdapter(null, ar.info(process));
    inst.processEvents();
    if (ar.status != c.WGPURequestAdapterStatus_Success) return failedOnlyByFault();
    const adapter = ar.adapterPtr();
    defer object.release(adapter);
    var dr: dt.DeviceResult = .{};
    const desc = dr.descriptor(process);
    _ = adapter.requestDevice(&desc, dr.info(process));
    inst.processEvents();
    if (dr.status != c.WGPURequestDeviceStatus_Success) return failedOnlyByFault();
    const device = dr.devicePtr();
    defer device.releasePublic();
    const dev = object.handleOf(c.WGPUDevice, device);
    const queue = port.wgpuDeviceGetQueue(dev);
    defer port.wgpuQueueRelease(queue);

    const a_desc: c.WGPUBufferDescriptor = .{ .usage = copy_src | copy_dst, .size = 256 };
    const a = port.wgpuDeviceCreateBuffer(dev, &a_desc) orelse return failedOnlyByFault(); // only a failed allocation of the object itself gives null
    defer port.wgpuBufferRelease(a);
    const b_desc: c.WGPUBufferDescriptor = .{ .usage = copy_dst | map_read, .size = 256 };
    const b = port.wgpuDeviceCreateBuffer(dev, &b_desc) orelse return failedOnlyByFault();
    defer port.wgpuBufferRelease(b);
    const data: [16]u8 = @splat(7);
    port.wgpuQueueWriteBuffer(queue, a, 0, &data, data.len);
    const enc = port.wgpuDeviceCreateCommandEncoder(dev, null) orelse return failedOnlyByFault();
    defer port.wgpuCommandEncoderRelease(enc);
    port.wgpuCommandEncoderCopyBufferToBuffer(enc, a, 0, b, 0, 256);
    const cb = port.wgpuCommandEncoderFinish(enc, null) orelse return failedOnlyByFault();
    port.wgpuQueueSubmit(queue, 1, &[_]c.WGPUCommandBuffer{cb});
    port.wgpuCommandBufferRelease(cb);
    var rec: bt.MapRecord = .{};
    _ = port.wgpuBufferMapAsync(b, c.WGPUMapMode_Read, 0, 256, rec.info(process));
    _ = port.wgpuDevicePoll(dev, 1, null);
    // The run nothing failed in must have worked all the way: the map succeeds and reads what was written.
    if (!fault.hostAllocInjected()) {
        try t.expectEqual(@as(c.WGPUMapAsyncStatus, c.WGPUMapAsyncStatus_Success), rec.status);
        const bytes: [*]const u8 = @ptrCast(port.wgpuBufferGetConstMappedRange(b, 0, 16).?);
        try t.expectEqualSlices(u8, &data, bytes[0..16]);
    }
    if (rec.status == c.WGPUMapAsyncStatus_Success) port.wgpuBufferUnmap(b);
}

/// Ends a scenario that could not go on: fine when an allocation was failed on purpose, a test failure otherwise.
fn failedOnlyByFault() !void {
    try t.expect(fault.hostAllocInjected());
}

test "failHostAlloc fails each instance allocation in turn and nothing leaks (the leak check panics otherwise), on both queue paths" {
    fault.reset();
    defer fault.reset();
    for (dt.queue_paths) |fallback| {
        dt.usePath(fallback);
        defer dt.usePath(null);
        var k: u64 = 0;
        while (true) : (k += 1) {
            fault.reset();
            fault.failHostAlloc(k);
            try hostScenario();
            if (!fault.hostAllocInjected()) break;
        }
        try t.expect(k > 10);
    }
}
