//! Windows-only: the frame loop tests shared with Linux (`frame_loop_window_tests.zig`), over Win32 windows.
const std = @import("std");
const gpu = @import("gpu.zig");
const surface = @import("surface.zig");
const win32 = @import("surface_win32.zig");
const input = @import("wgz_input");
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
    try shared.renders(Window, .spawned);
}

test "frame loop: renders on its own thread, follows resizes, runs posted closures, stops cleanly (FrameLoop.run on the caller thread)" {
    try shared.renders(Window, .caller);
}

test "frame loop with on_tick: idle renders nothing, a wake or post ticks at once, render resumes frames, stop wakes the sleeper" {
    try shared.idles(Window, .spawned);
}

test "frame loop with on_tick: idle renders nothing, a wake or post ticks at once, render resumes frames, stop wakes the sleeper (FrameLoop.run on the caller thread)" {
    try shared.idles(Window, .caller);
}

test "frame loop: a frame the tick asked for is retried until presented after a failed acquire or view, without a second wake" {
    try shared.retriesOwed(Window, .spawned);
}

test "frame loop: a frame the tick asked for is retried until presented after a failed acquire or view, without a second wake (FrameLoop.run on the caller thread)" {
    try shared.retriesOwed(Window, .caller);
}

test "frame loop: driver acquire and present faults reconfigure the surface and the owed frame is still presented (port only)" {
    try shared.driverFaults(Window, .spawned);
}

test "frame loop: driver acquire and present faults reconfigure the surface and the owed frame is still presented (port only) (FrameLoop.run on the caller thread)" {
    try shared.driverFaults(Window, .caller);
}

test "frame loop: invalidate yields one forced frame from an idle loop" {
    try shared.invalidates(Window, .spawned);
}

test "frame loop: invalidate yields one forced frame from an idle loop (FrameLoop.run on the caller thread)" {
    try shared.invalidates(Window, .caller);
}

test "frame loop: commands, a failing tick or frame, device errors and a window sized to nothing and back" {
    try shared.commandsAndErrors(Window, .spawned);
}

test "frame loop: commands, a failing tick or frame, device errors and a window sized to nothing and back (FrameLoop.run on the caller thread)" {
    try shared.commandsAndErrors(Window, .caller);
}

test "frame loop: a surface that cannot be configured reports failed acquires and retries without a frame (port only)" {
    try shared.unconfigurable(Window, .spawned);
}

test "frame loop: a surface that cannot be configured reports failed acquires and retries without a frame (port only) (FrameLoop.run on the caller thread)" {
    try shared.unconfigurable(Window, .caller);
}

test "frame loop: a stop wakes a loop sleeping in a long idle wait" {
    try shared.stopWakesIdle(Window, .spawned);
}

test "frame loop: a stop wakes a loop sleeping in a long idle wait (FrameLoop.run on the caller thread)" {
    try shared.stopWakesIdle(Window, .caller);
}

test "frame loop: a callback on the loop thread can stop it (tick, frame, closure), and the run ends with stopped queued" {
    try shared.quitsFromCallbacks(Window, .spawned);
}

test "frame loop: a callback on the loop thread can stop it (tick, frame, closure), and the run ends with stopped queued (FrameLoop.run on the caller thread)" {
    try shared.quitsFromCallbacks(Window, .caller);
}

test "frame loop: a tick sets the poll interval in nanoseconds and the polling ticks follow it" {
    try shared.pollPacing(Window, .spawned);
}

test "frame loop: a tick sets the poll interval in nanoseconds and the polling ticks follow it (FrameLoop.run on the caller thread)" {
    try shared.pollPacing(Window, .caller);
}

test "frame loop: a minimised (zero-sized) window keeps ticking without rendering and its tick sees a close request" {
    try shared.minimisedTicks(Window, .spawned);
}

test "frame loop: a minimised (zero-sized) window keeps ticking without rendering and its tick sees a close request (FrameLoop.run on the caller thread)" {
    try shared.minimisedTicks(Window, .caller);
}

test "frame loop: run on the calling thread runs every callback there, takes work from other threads and stops from another" {
    try shared.callerThread(Window);
}

test "frame loop: deinit detaches the loop from the window's input queue, so it can be freed while the window still pushes" {
    try shared.freedBeforeWindow(Window);
}
