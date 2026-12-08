//! The `fault` module's port faults on the D3D12 backend against `fake_d3d12.zig`: `failDriver(.queue_submit)` raised at
//! `ExecuteCommandLists`, `hangAfterSubmit` with `hangTimeoutMs`, and `failHostAlloc` on the instance allocator.
const std = @import("std");
const c = @import("c");
const fault = @import("fault");
const d3d = @import("../d3d12.zig");
const object = @import("../object.zig");
const port = @import("../port.zig");
const instance_mod = @import("../instance.zig");
const dt = @import("../vulkan/driver_tests.zig");
const fake = @import("fake_d3d12.zig");

const t = std.testing;
const spontaneous = c.WGPUCallbackMode_AllowSpontaneous;
const process = c.WGPUCallbackMode_AllowProcessEvents;
const discrete: fake.Adapter = .{ .name = "Arc" };

/// A device on the fake with its queue, and what its callbacks saw.
const Rig = struct {
    inst: *instance_mod.Instance,
    adapter: *@import("../adapter.zig").Adapter,
    dev: c.WGPUDevice,
    queue: c.WGPUQueue,
    result: dt.DeviceResult = .{},

    fn init(self: *Rig, cfg: fake.Config) !void {
        fake.reset(cfg);
        self.result = .{};
        self.inst = try instance_mod.Instance.create(std.heap.page_allocator, true, fake.source(), .{});
        var ar: dt.AdapterResult = .{};
        _ = self.inst.requestAdapter(null, ar.info(spontaneous));
        self.adapter = ar.adapterPtr();
        const desc = self.result.descriptor(process);
        _ = self.adapter.requestDevice(&desc, self.result.info(spontaneous));
        self.dev = self.result.device;
        self.queue = port.wgpuDeviceGetQueue(self.dev);
    }

    fn submitEmpty(self: *Rig) void {
        const enc = port.wgpuDeviceCreateCommandEncoder(self.dev, null);
        const cb = port.wgpuCommandEncoderFinish(enc, null);
        port.wgpuQueueSubmit(self.queue, 1, &[_]c.WGPUCommandBuffer{cb});
        port.wgpuCommandBufferRelease(cb);
        port.wgpuCommandEncoderRelease(enc);
    }

    fn device(self: *const Rig) *@import("../device.zig").Device {
        return self.result.devicePtr();
    }

    fn lostText(self: *const Rig) []const u8 {
        return self.result.lost_text[0..self.result.lost_len];
    }

    fn deinit(self: *Rig) !void {
        port.wgpuQueueRelease(self.queue);
        port.wgpuDeviceRelease(self.dev);
        object.release(self.adapter);
        self.inst.releasePublic();
        try fake.expectNothingLive();
    }
};

test "a submit that fails with DEVICE_REMOVED waits for the earlier work, loses the device and frees everything" {
    fault.reset();
    defer fault.reset();
    var rig: Rig = undefined;
    try rig.init(.{ .adapters = &.{discrete}, .auto_complete = false });
    rig.submitEmpty(); // still running on the fake GPU when the next submit fails
    fault.failDriver(.queue_submit, 0);
    rig.submitEmpty();
    try t.expect(fault.driverInjected());
    try t.expectEqual(@as(u32, 1), fake.seen.executes); // the failed one was not made
    try t.expectEqual(@as(u64, 1), fake.seen.last_wait_value);
    try t.expectEqual(d3d.infinite, fake.seen.last_wait_ms);
    try t.expect(rig.device().isLost());
    rig.inst.processEvents();
    try t.expectEqual(@as(usize, 1), rig.result.lost_calls);
    var want: [128]u8 = undefined;
    try t.expectEqualStrings(try std.fmt.bufPrint(&want, "the device was lost: {s} failed with DeviceLost", .{rig.device().hal.callName(.submit)}), rig.lostText());
    try rig.deinit();
}

test "a hung submission makes poll(true) wait out the lowered hang timeout and lose the device" {
    fault.reset();
    defer fault.reset();
    var rig: Rig = undefined;
    try rig.init(.{ .adapters = &.{discrete} });
    fault.hangTimeoutMs(5);
    fault.hangAfterSubmit(0);
    rig.submitEmpty();
    try t.expect(port.wgpuDevicePoll(rig.dev, 1, null) != 0); // lost: nothing left that can finish
    try t.expectEqual(@as(u64, std.math.maxInt(u64)), fake.seen.last_wait_value);
    try t.expectEqual(@as(u32, 5), fake.seen.last_wait_ms);
    try t.expect(rig.device().isLost());
    rig.inst.processEvents();
    try t.expectEqualStrings("the device hung: submission 1 did not complete within 5 ms", rig.lostText());
    try rig.deinit();
}

/// An instance on the fake, a device, empty submissions and a wait, through the instance allocator; every step may fail. Leaks
/// panic in the instance's leak check; what the fake still holds fails the test.
fn hostScenario() !void {
    fake.reset(.{ .adapters = &.{discrete} });
    defer fake.expectNothingLive() catch @panic("the fake D3D12 still holds objects");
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
    for (0..2) |_| {
        const enc = port.wgpuDeviceCreateCommandEncoder(dev, null) orelse return failedOnlyByFault();
        defer port.wgpuCommandEncoderRelease(enc);
        const cb = port.wgpuCommandEncoderFinish(enc, null) orelse return failedOnlyByFault();
        port.wgpuQueueSubmit(queue, 1, &[_]c.WGPUCommandBuffer{cb});
        port.wgpuCommandBufferRelease(cb);
    }
    const idle = port.wgpuDevicePoll(dev, 1, null) != 0;
    // The run nothing failed in must have worked all the way.
    if (!fault.hostAllocInjected()) {
        try t.expect(idle);
        try t.expectEqual(@as(u64, 2), device.completed);
    }
}

fn failedOnlyByFault() !void {
    try t.expect(fault.hostAllocInjected());
}

test "failHostAlloc fails each instance allocation in turn on D3D12 and nothing leaks" {
    fault.reset();
    defer fault.reset();
    var k: u64 = 0;
    while (true) : (k += 1) {
        fault.reset();
        fault.failHostAlloc(k);
        try hostScenario();
        if (!fault.hostAllocInjected()) break;
    }
    try t.expect(k > 5);
}
