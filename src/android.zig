//! Android platform helpers (Android targets only): a `std.log` sink that writes to logcat.
//!
//! A library root opts in with `pub const std_options: std.Options = .{ .logFn = wgz.android.logFn };`.
const std = @import("std");
const builtin = @import("builtin");

comptime {
    if (!builtin.target.abi.isAndroid()) @compileError("android is Android-only");
}

extern "log" fn __android_log_write(prio: c_int, tag: [*:0]const u8, text: [*:0]const u8) c_int;

const prio_debug = 3;
const prio_info = 4;
const prio_warn = 5;
const prio_error = 6;

/// Writes one line to logcat under the tag `wgz` (or the log scope's name when it is not `default`).
pub fn logFn(comptime level: std.log.Level, comptime scope: @EnumLiteral(), comptime fmt: []const u8, args: anytype) void {
    var buf: [1024]u8 = undefined;
    const text = std.mem.printSentinel(&buf, fmt, args, 0) catch blk: {
        // Truncated: keep what fits, still terminated.
        buf[buf.len - 1] = 0;
        break :blk buf[0 .. buf.len - 1 :0];
    };
    const tag: [:0]const u8 = if (scope == .default) "wgz" else @tagName(scope);
    const prio: c_int = switch (level) {
        .err => prio_error,
        .warn => prio_warn,
        .info => prio_info,
        .debug => prio_debug,
    };
    _ = __android_log_write(prio, tag.ptr, text.ptr);
}

extern "android" fn ANativeWindow_acquire(window: *anyopaque) void;
extern "android" fn ANativeWindow_release(window: *anyopaque) void;

/// Takes a reference on an `ANativeWindow*` so it outlives the caller's own (pair with `releaseWindow`).
pub fn acquireWindow(window: *anyopaque) void {
    ANativeWindow_acquire(window);
}

/// Drops a reference taken by `acquireWindow`.
pub fn releaseWindow(window: *anyopaque) void {
    ANativeWindow_release(window);
}
