//! Windows-only: the frame loop tests shared with Linux (`frame_loop_window_tests.zig`), over Win32 windows.
const std = @import("std");
const gpu = @import("gpu.zig");
const surface = @import("surface.zig");
const win32 = @import("surface_win32.zig");
const input = @import("input.zig");
const shared = @import("frame_loop_window_tests.zig");

/// A hidden host window with a child that fills it.
const Window = struct {
    host: *win32.HostWindow,
    child: *win32.ChildWindow,

    pub fn open(alloc: std.mem.Allocator, width: u32, height: u32) !Window {
        const host = try win32.HostWindow.create(alloc, std.unicode.utf8ToUtf16LeStringLiteral("wgz frame loop test"), width, height, false);
        errdefer host.destroy();
        const child = try win32.ChildWindow.create(alloc, host.hwnd, .{ .width = width, .height = height });
        errdefer child.destroy();
        host.attach(child);
        return .{ .host = host, .child = child };
    }
    pub fn close(self: *Window) void {
        self.child.destroy();
        self.host.destroy();
    }
    pub fn setMetricsHook(self: *Window, hook: win32.MetricsHook, ctx: ?*anyopaque) void {
        self.child.setMetricsHook(hook, ctx);
    }
    pub fn metrics(self: *const Window) input.Metrics {
        return self.child.metrics();
    }
    pub fn queue(self: *Window) *input.InputQueue {
        return &self.child.input;
    }
    pub fn createSurface(self: *Window, instance: gpu.Instance) gpu.Error!surface.Surface {
        return self.child.createSurface(instance);
    }
    pub fn resize(self: *Window, width: u32, height: u32) void {
        self.host.resizeClient(width, height);
    }
    pub fn pump(self: *Window) bool {
        return self.host.pump();
    }
};

test "frame loop: renders on its own thread, follows resizes, runs posted closures, stops cleanly" {
    try shared.renders(Window);
}

test "frame loop with on_tick: idle renders nothing, a wake or post ticks at once, render resumes frames, stop wakes the sleeper" {
    try shared.idles(Window);
}

test "frame loop: a frame the tick asked for is retried until presented after a failed acquire or view, without a second wake" {
    try shared.retriesOwed(Window);
}

test "frame loop: driver acquire and present faults reconfigure the surface and the owed frame is still presented (port only)" {
    try shared.driverFaults(Window);
}

test "frame loop: invalidate yields one forced frame from an idle loop" {
    try shared.invalidates(Window);
}

test "frame loop: commands, a failing tick or frame, device errors and a window sized to nothing and back" {
    try shared.commandsAndErrors(Window);
}

test "frame loop: a surface that cannot be configured reports failed acquires and retries without a frame (port only)" {
    try shared.unconfigurable(Window);
}
