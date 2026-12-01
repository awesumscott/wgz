//! Callback modes, the instance's list of ready callbacks, and futures.
//!
//! The port has no `wgpuInstanceWaitAny`, so a `WaitAnyOnly` callback could never fire. `AllowProcessEvents` callbacks are queued
//! and fired by `wgpuInstanceProcessEvents` (or by `wgpuDevicePoll` when tagged with that device); `AllowSpontaneous` ones fire
//! inline. The lists are plain data: the instance locks around them and fires callbacks after releasing its lock, so they may
//! call back into the API.
const std = @import("std");
const c = @import("c");

/// What to do with a callback of a given mode.
pub const Route = enum {
    /// Fire from `processEvents` or `poll`.
    queue,
    /// Fire before the call returns.
    immediately,
    /// A mode the port cannot honour; a Debug build panics, other builds queue it.
    unsupported,
};

/// The route of `mode`.
pub fn route(mode: c.WGPUCallbackMode) Route {
    return switch (mode) {
        c.WGPUCallbackMode_AllowProcessEvents => .queue,
        c.WGPUCallbackMode_AllowSpontaneous => .immediately,
        else => .unsupported,
    };
}

/// A text message small enough to live inside a ready-list entry.
pub const Message = struct {
    buf: [256]u8 = undefined,
    len: usize = 0,

    /// A message holding `text` (cut to fit).
    pub fn init(str: []const u8) Message {
        var m: Message = .{};
        m.len = @min(str.len, m.buf.len);
        @memcpy(m.buf[0..m.len], str[0..m.len]);
        return m;
    }

    /// A message formatted from `fmt` and `args` (cut to fit).
    pub fn print(comptime fmt: []const u8, args: anytype) Message {
        var m: Message = .{};
        var w: std.Io.Writer = .fixed(&m.buf);
        w.print(fmt, args) catch {};
        m.len = w.buffered().len;
        return m;
    }

    /// The text as a `WGPUStringView` into this message.
    pub fn view(self: *const Message) c.WGPUStringView {
        return .{ .data = &self.buf, .length = self.len };
    }

    /// The text.
    pub fn text(self: *const Message) []const u8 {
        return self.buf[0..self.len];
    }
};

/// Why a map callback runs: its turn came, or it can never be pumped (the instance was released) or queued (out of memory).
pub const MapOutcome = enum { ready, cancelled, oom };

/// A callback waiting to fire, with its arguments.
pub const Payload = union(enum) {
    /// A buffer map that is waiting for its turn. The buffer owns the callback and decides the status when `run` is called, so
    /// that a map unmapped or released in the meantime fires once, as `Aborted`, and this entry then does nothing. `run` also
    /// drops the reference the entry holds on the buffer.
    map: struct { ctx: *anyopaque, run: *const fn (ctx: *anyopaque, token: u64, outcome: MapOutcome) void, token: u64 },
    /// A map callback with its status already decided (a validation failure).
    map_done: struct { info: c.WGPUBufferMapCallbackInfo, status: c.WGPUMapAsyncStatus },
    adapter: struct { info: c.WGPURequestAdapterCallbackInfo, status: c.WGPURequestAdapterStatus, adapter: c.WGPUAdapter },
    device: struct { info: c.WGPURequestDeviceCallbackInfo, status: c.WGPURequestDeviceStatus, device: c.WGPUDevice },
    /// `device` is the live device the loss is reported for; it is null when the device is gone (destroyed, or forgotten by
    /// `Ready.forgetDevice` while the report waited).
    lost: struct { info: c.WGPUDeviceLostCallbackInfo, reason: c.WGPUDeviceLostReason, device: c.WGPUDevice = null },
};

/// One ready callback.
pub const Entry = struct {
    /// Order of arrival, set by `Ready.push`.
    seq: u64 = 0,
    /// The id (`Instance.nextId`) of the device whose `poll` may fire it, or 0 for instance-level ones (adapter and device
    /// requests). Ids are never reused, unlike addresses.
    tag: u64 = 0,
    message: Message = .{},
    payload: Payload,
};

/// Calls the callback of `e`. Callbacks without a function are dropped.
pub fn fire(e: *const Entry) void {
    switch (e.payload) {
        .map => |m| m.run(m.ctx, m.token, .ready),
        .map_done => |d| if (d.info.callback) |cb| cb(d.status, e.message.view(), d.info.userdata1, d.info.userdata2),
        .adapter => |a| if (a.info.callback) |cb| cb(a.status, a.adapter, e.message.view(), a.info.userdata1, a.info.userdata2),
        .device => |d| if (d.info.callback) |cb| cb(d.status, d.device, e.message.view(), d.info.userdata1, d.info.userdata2),
        .lost => |l| if (l.info.callback) |cb| {
            var device = l.device; // null when the device is being destroyed or already gone
            cb(&device, l.reason, e.message.view(), l.info.userdata1, l.info.userdata2);
        },
    }
}

/// The instance's queue of ready callbacks, oldest first. Not synchronised.
pub const Ready = struct {
    list: std.ArrayList(Entry) = .empty,
    next_seq: u64 = 0,

    /// Appends `entry`, stamping its order.
    pub fn push(self: *Ready, gpa: std.mem.Allocator, entry: Entry) error{OutOfMemory}!void {
        var e = entry;
        e.seq = self.next_seq;
        try self.list.append(gpa, e);
        self.next_seq += 1;
    }

    /// A cut-off for `take`: entries pushed later (by callbacks that run in between) wait for the next pump.
    pub fn mark(self: *const Ready) u64 {
        return self.next_seq;
    }

    /// Removes and returns the oldest entry below `limit` that `only` (a device tag, or 0 for any) allows.
    pub fn take(self: *Ready, only: u64, limit: u64) ?Entry {
        for (self.list.items, 0..) |e, i| {
            if (e.seq >= limit) return null;
            if (only != 0 and e.tag != only) continue;
            return self.list.orderedRemove(i);
        }
        return null;
    }

    /// Detaches the waiting loss reports of the device tagged `tag` from its handle, which is about to be freed.
    pub fn forgetDevice(self: *Ready, tag: u64) void {
        for (self.list.items) |*e| {
            if (e.tag == tag and e.payload == .lost) e.payload.lost.device = null;
        }
    }

    /// Frees the list.
    pub fn deinit(self: *Ready, gpa: std.mem.Allocator) void {
        self.list.deinit(gpa);
    }
};

/// Source of future ids. Nothing reads them: the port has no `wgpuInstanceWaitAny`.
pub const Futures = struct {
    next_id: std.atomic.Value(u64) = .init(1),

    /// A future with a fresh id.
    pub fn make(self: *Futures) c.WGPUFuture {
        return .{ .id = self.next_id.fetchAdd(1, .monotonic) };
    }
};

const Recorder = struct {
    calls: usize = 0,
    status: c_uint = 0,
    text: [64]u8 = undefined,
    text_len: usize = 0,
    ud2: ?*anyopaque = null,

    fn onAdapter(status: c.WGPURequestAdapterStatus, _: c.WGPUAdapter, msg: c.WGPUStringView, ud1: ?*anyopaque, ud2: ?*anyopaque) callconv(.c) void {
        const self: *Recorder = @ptrCast(@alignCast(ud1.?));
        self.calls += 1;
        self.status = status;
        self.text_len = msg.length;
        @memcpy(self.text[0..msg.length], msg.data[0..msg.length]);
        self.ud2 = ud2;
    }

    fn onLost(device: [*c]const c.WGPUDevice, reason: c.WGPUDeviceLostReason, msg: c.WGPUStringView, ud1: ?*anyopaque, _: ?*anyopaque) callconv(.c) void {
        const self: *Recorder = @ptrCast(@alignCast(ud1.?));
        self.calls += 1;
        self.status = reason;
        self.text_len = msg.length;
        std.debug.assert(device != null and device.* == null);
    }

    fn onDevice(status: c.WGPURequestDeviceStatus, _: c.WGPUDevice, _: c.WGPUStringView, ud1: ?*anyopaque, _: ?*anyopaque) callconv(.c) void {
        const self: *Recorder = @ptrCast(@alignCast(ud1.?));
        self.calls += 1;
        self.status = status;
    }

    fn adapterEntry(self: *Recorder, status: c.WGPURequestAdapterStatus, text: []const u8) Entry {
        return .{ .message = .init(text), .payload = .{ .adapter = .{
            .info = .{ .mode = c.WGPUCallbackMode_AllowProcessEvents, .callback = onAdapter, .userdata1 = self },
            .status = status,
            .adapter = null,
        } } };
    }
};

test "route sends process-events callbacks to the queue and spontaneous ones inline" {
    try std.testing.expectEqual(Route.queue, route(c.WGPUCallbackMode_AllowProcessEvents));
    try std.testing.expectEqual(Route.immediately, route(c.WGPUCallbackMode_AllowSpontaneous));
}

test "route rejects WaitAnyOnly, which nothing could ever fire, and unknown modes" {
    try std.testing.expectEqual(Route.unsupported, route(c.WGPUCallbackMode_WaitAnyOnly));
    try std.testing.expectEqual(Route.unsupported, route(0));
}

test "a message keeps its text, cuts what does not fit and exposes a string view" {
    const m: Message = .init("no adapter");
    try std.testing.expectEqualStrings("no adapter", m.text());
    try std.testing.expectEqual(@as(usize, 10), m.view().length);
    const long: Message = .init(&@as([300]u8, @splat('x')));
    try std.testing.expectEqual(@as(usize, 256), long.len);
    const p: Message = .print("feature {d} is not supported", .{7});
    try std.testing.expectEqualStrings("feature 7 is not supported", p.text());
}

test "fire delivers status, message and both user data words" {
    var r: Recorder = .{};
    var marker: u8 = 0;
    var e = r.adapterEntry(c.WGPURequestAdapterStatus_Unavailable, "none");
    e.payload.adapter.info.userdata2 = &marker;
    fire(&e);
    try std.testing.expectEqual(@as(usize, 1), r.calls);
    try std.testing.expectEqual(@as(c_uint, c.WGPURequestAdapterStatus_Unavailable), r.status);
    try std.testing.expectEqualStrings("none", r.text[0..r.text_len]);
    try std.testing.expect(r.ud2 == @as(?*anyopaque, &marker));
}

test "fire passes a device request and a device loss to their callbacks and ignores a missing function" {
    var r: Recorder = .{};
    fire(&.{ .payload = .{ .device = .{ .info = .{ .callback = Recorder.onDevice, .userdata1 = &r }, .status = c.WGPURequestDeviceStatus_Error, .device = null } } });
    try std.testing.expectEqual(@as(c_uint, c.WGPURequestDeviceStatus_Error), r.status);
    fire(&.{ .message = .init("gone"), .payload = .{ .lost = .{ .info = .{ .callback = Recorder.onLost, .userdata1 = &r }, .reason = c.WGPUDeviceLostReason_Destroyed } } });
    try std.testing.expectEqual(@as(c_uint, c.WGPUDeviceLostReason_Destroyed), r.status);
    try std.testing.expectEqual(@as(usize, 2), r.calls);
    fire(&.{ .payload = .{ .adapter = .{ .info = .{}, .status = c.WGPURequestAdapterStatus_Success, .adapter = null } } });
    fire(&.{ .payload = .{ .device = .{ .info = .{}, .status = c.WGPURequestDeviceStatus_Success, .device = null } } });
    fire(&.{ .payload = .{ .lost = .{ .info = .{}, .reason = c.WGPUDeviceLostReason_Unknown } } });
    try std.testing.expectEqual(@as(usize, 2), r.calls);
}

test "ready entries come out oldest first" {
    var r: Recorder = .{};
    var ready: Ready = .{};
    defer ready.deinit(std.testing.allocator);
    try ready.push(std.testing.allocator, r.adapterEntry(1, "a"));
    try ready.push(std.testing.allocator, r.adapterEntry(2, "b"));
    const limit = ready.mark();
    try std.testing.expectEqualStrings("a", ready.take(0, limit).?.message.text());
    try std.testing.expectEqualStrings("b", ready.take(0, limit).?.message.text());
    try std.testing.expect(ready.take(0, limit) == null);
}

test "take honours the device tag and the cut-off" {
    var r: Recorder = .{};
    var ready: Ready = .{};
    defer ready.deinit(std.testing.allocator);
    var e = r.adapterEntry(1, "none");
    try ready.push(std.testing.allocator, e);
    e.tag = 1;
    try ready.push(std.testing.allocator, e);
    e.tag = 2;
    try ready.push(std.testing.allocator, e);
    const limit = ready.mark();
    try ready.push(std.testing.allocator, e); // arrives after the cut-off
    try std.testing.expect(ready.take(2, limit).?.tag == 2);
    try std.testing.expect(ready.take(2, limit) == null); // the later d2 entry waits
    try std.testing.expect(ready.take(1, limit).?.tag == 1);
    try std.testing.expect(ready.take(0, limit).?.tag == 0);
    try std.testing.expect(ready.take(0, limit) == null);
    try std.testing.expectEqual(@as(usize, 1), ready.list.items.len);
}

test "futures carry increasing ids" {
    var f: Futures = .{};
    const a = f.make();
    const b = f.make();
    try std.testing.expect(b.id > a.id);
    try std.testing.expect(a.id != 0);
}

test "forgetDevice detaches only that device's waiting loss reports" {
    var r: Recorder = .{};
    var ready: Ready = .{};
    defer ready.deinit(std.testing.allocator);
    var handle: u8 = 0;
    const live: c.WGPUDevice = @ptrCast(&handle);
    const lost: Payload = .{ .lost = .{ .info = .{}, .reason = c.WGPUDeviceLostReason_Unknown, .device = live } };
    try ready.push(std.testing.allocator, .{ .tag = 1, .payload = lost });
    try ready.push(std.testing.allocator, .{ .tag = 2, .payload = lost });
    try ready.push(std.testing.allocator, r.adapterEntry(1, "x"));
    ready.forgetDevice(1);
    try std.testing.expect(ready.list.items[0].payload.lost.device == null);
    try std.testing.expect(ready.list.items[1].payload.lost.device != null);
}

test "a loss report hands its live device to the callback" {
    const Seen = struct {
        var device: c.WGPUDevice = null;
        fn on(d: [*c]const c.WGPUDevice, _: c.WGPUDeviceLostReason, _: c.WGPUStringView, _: ?*anyopaque, _: ?*anyopaque) callconv(.c) void {
            device = d.*;
        }
    };
    var handle: u8 = 0;
    fire(&.{ .payload = .{ .lost = .{ .info = .{ .callback = Seen.on }, .reason = c.WGPUDeviceLostReason_Unknown, .device = @ptrCast(&handle) } } });
    try std.testing.expect(@intFromPtr(Seen.device) == @intFromPtr(&handle));
}
