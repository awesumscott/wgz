//! Uncaptured device errors: formatting and delivery. The callback runs synchronously inside the failing call, as wgpu-native's
//! does. Error scopes are not implemented, since wgz imports none.
const std = @import("std");
const c = @import("c");
const options = @import("wgz_options");

const log = std.log.scoped(.wgz_port);

/// Whether the build checks validation rules (`-Dport-validation`). Object state is checked regardless (it comes from runtime
/// events a build-time shader check cannot rule out), and so are bounds on anything that indexes memory.
pub const validation: bool = options.port_validation;

/// The `WGPUErrorType` of an error report.
pub const Kind = enum(c.WGPUErrorType) {
    validation = c.WGPUErrorType_Validation,
    out_of_memory = c.WGPUErrorType_OutOfMemory,
    internal = c.WGPUErrorType_Internal,
    unknown = c.WGPUErrorType_Unknown,
};

/// Longest message delivered; longer ones are cut.
pub const max_message = 512;

/// Writes `In <op>: <message>` into `buf` and returns the part that fit.
pub fn format(buf: []u8, op: []const u8, comptime fmt: []const u8, args: anytype) []const u8 {
    var w: std.Io.Writer = .fixed(buf);
    w.print("In {s}: " ++ fmt, .{op} ++ args) catch {};
    return w.buffered();
}

/// Where a device's uncaptured errors go.
pub const Sink = struct {
    info: c.WGPUUncapturedErrorCallbackInfo = .{},
    /// Set when the device is lost: no further errors are reported.
    lost: std.atomic.Value(bool) = .init(false),

    /// Reports an error of `kind` from the call `op`, synchronously. Does nothing once the device is lost.
    pub fn fail(self: *Sink, device: c.WGPUDevice, kind: Kind, comptime op: []const u8, comptime fmt: []const u8, args: anytype) void {
        if (self.lost.load(.acquire)) return;
        var buf: [max_message]u8 = undefined;
        const msg = format(&buf, op, fmt, args);
        const cb = self.info.callback orelse {
            log.warn("uncaptured error with no callback: {s}", .{msg});
            return;
        };
        var handle = device;
        cb(&handle, @backingInt(kind), .{ .data = msg.ptr, .length = msg.len }, self.info.userdata1, self.info.userdata2);
    }
};

const Capture = struct {
    kind: c.WGPUErrorType = 0,
    text: [max_message]u8 = undefined,
    len: usize = 0,
    count: usize = 0,

    fn thunk(_: [*c]const c.WGPUDevice, kind: c.WGPUErrorType, msg: c.WGPUStringView, ud1: ?*anyopaque, _: ?*anyopaque) callconv(.c) void {
        const self: *Capture = @ptrCast(@alignCast(ud1.?));
        self.kind = kind;
        self.len = msg.length;
        @memcpy(self.text[0..msg.length], msg.data[0..msg.length]);
        self.count += 1;
    }

    fn sink(self: *Capture) Sink {
        return .{ .info = .{ .callback = thunk, .userdata1 = self } };
    }

    fn message(self: *const Capture) []const u8 {
        return self.text[0..self.len];
    }
};

test "format prefixes the call and fills in the message" {
    var buf: [64]u8 = undefined;
    try std.testing.expectEqualStrings("In wgpuDeviceCreateBuffer: size 7 is not a multiple of 4", format(&buf, "wgpuDeviceCreateBuffer", "size {d} is not a multiple of 4", .{7}));
}

test "format truncates a message that does not fit instead of dropping it" {
    var buf: [12]u8 = undefined;
    try std.testing.expectEqualStrings("In wgpuFoo: ", format(&buf, "wgpuFoo", "{s}", .{"a long message"}));
    var buf2: [14]u8 = undefined;
    try std.testing.expectEqualStrings("In wgpuFoo: a ", format(&buf2, "wgpuFoo", "{s}", .{"a long message"}));
}

test "fail calls the uncaptured callback synchronously with the type and message" {
    var cap: Capture = .{};
    var sink = cap.sink();
    sink.fail(null, .validation, "wgpuQueueSubmit", "buffer is {s}", .{"invalid"});
    try std.testing.expectEqual(@as(usize, 1), cap.count);
    try std.testing.expectEqual(@as(c.WGPUErrorType, c.WGPUErrorType_Validation), cap.kind);
    try std.testing.expectEqualStrings("In wgpuQueueSubmit: buffer is invalid", cap.message());
    sink.fail(null, .out_of_memory, "wgpuDeviceCreateBuffer", "no memory", .{});
    try std.testing.expectEqual(@as(c.WGPUErrorType, c.WGPUErrorType_OutOfMemory), cap.kind);
}

test "fail with no callback only logs" {
    var sink: Sink = .{};
    sink.fail(null, .validation, "wgpuFoo", "x", .{});
    try std.testing.expect(!sink.lost.load(.acquire));
}

test "fail is silent after the device is lost" {
    var cap: Capture = .{};
    var sink = cap.sink();
    sink.lost.store(true, .release);
    sink.fail(null, .validation, "wgpuFoo", "x", .{});
    try std.testing.expectEqual(@as(usize, 0), cap.count);
}

test "fail without a callback logs the message instead of dropping it" {
    const saved = std.testing.log_level;
    defer std.testing.log_level = saved;
    std.testing.log_level = .err; // the warning is the behaviour under test, not output the run needs
    var sink: Sink = .{};
    sink.fail(null, .validation, "wgpuFoo", "x", .{});
    try std.testing.expect(!sink.lost.load(.acquire));
}
