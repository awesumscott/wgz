//! The Vulkan surface of a Linux window and the frame loop on it, against an Xvfb of the test's own and the system's Vulkan driver
//! (lavapipe here): the frame loop tests shared with Win32 (`../frame_loop_window_tests.zig`), pixels read back with `GetImage`
//! before and after a resize, `Expose` driving `FrameLoop.invalidate`, and `createSurface` without libxcb or a server.
const std = @import("std");
const gpu = @import("../gpu.zig");
const surface = @import("../surface.zig");
const input = @import("../input.zig");
const sync = @import("../sync.zig");
const frame_loop = @import("../frame_loop.zig");
const shared = @import("../frame_loop_window_tests.zig");
const x11 = @import("x11.zig");
const xcb = @import("xcb.zig");
const xvfb = @import("xvfb.zig");
const win = @import("window.zig");
const T = std.testing;

const no_auth = "/nonexistent/Xauthority";

/// A server, `DISPLAY` pointing at it, and a second connection to poke it with. One per test.
const Rig = struct {
    srv: xvfb.Server,
    poke: x11.Conn,
    saved_xauth: ?[:0]u8,

    fn start() !*Rig {
        const self = try T.allocator.create(Rig);
        errdefer T.allocator.destroy(self);
        self.srv = try xvfb.Server.start(.{});
        errdefer self.srv.stop();
        self.saved_xauth = if (std.c.getenv("XAUTHORITY")) |p| try T.allocator.dupeSentinel(u8, std.mem.span(p), 0) else null;
        xvfb.setEnv("XAUTHORITY", no_auth);
        xvfb.useDisplay(&self.srv);
        self.poke = try x11.Conn.connect(T.allocator, .{ .display = self.srv.display(), .authority_file = no_auth });
        return self;
    }

    fn stop(self: *Rig) void {
        self.poke.deinit();
        xvfb.clearDisplay();
        xvfb.restoreEnv("XAUTHORITY", self.saved_xauth);
        if (self.saved_xauth) |p| T.allocator.free(p);
        self.srv.stop();
        T.allocator.destroy(self);
    }
};

/// A mapped host window with a child that fills it: the adapter the shared frame loop tests run over. Every test of this file
/// holds a `Rig` first.
const Window = struct {
    host: *win.HostWindow,
    child: *win.ChildWindow,

    pub fn open(alloc: std.mem.Allocator, width: u32, height: u32) !Window {
        const host = try win.HostWindow.create(alloc, "wgz frame loop test", width, height, true, .auto);
        errdefer host.destroy();
        const child = try win.ChildWindow.create(alloc, .{ .host = host }, .{ .width = width, .height = height });
        errdefer child.destroy();
        host.attach(child);
        return .{ .host = host, .child = child };
    }
    pub fn close(self: *Window) void {
        self.child.destroy();
        self.host.destroy();
    }
    pub fn setMetricsHook(self: *Window, hook: win.MetricsHook, ctx: ?*anyopaque) void {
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
    const rig = try Rig.start();
    defer rig.stop();
    try shared.renders(Window, .spawned);
}

test "frame loop: renders on its own thread, follows resizes, runs posted closures, stops cleanly (FrameLoop.run on the caller thread)" {
    const rig = try Rig.start();
    defer rig.stop();
    try shared.renders(Window, .caller);
}

test "frame loop with on_tick: idle renders nothing, a wake or post ticks at once, render resumes frames, stop wakes the sleeper" {
    const rig = try Rig.start();
    defer rig.stop();
    try shared.idles(Window, .spawned);
}

test "frame loop with on_tick: idle renders nothing, a wake or post ticks at once, render resumes frames, stop wakes the sleeper (FrameLoop.run on the caller thread)" {
    const rig = try Rig.start();
    defer rig.stop();
    try shared.idles(Window, .caller);
}

test "frame loop: a frame the tick asked for is retried until presented after a failed acquire or view, without a second wake" {
    const rig = try Rig.start();
    defer rig.stop();
    try shared.retriesOwed(Window, .spawned);
}

test "frame loop: a frame the tick asked for is retried until presented after a failed acquire or view, without a second wake (FrameLoop.run on the caller thread)" {
    const rig = try Rig.start();
    defer rig.stop();
    try shared.retriesOwed(Window, .caller);
}

test "frame loop: driver acquire and present faults reconfigure the surface and the owed frame is still presented (port only)" {
    if (gpu.impl != .port) return error.SkipZigTest;
    const rig = try Rig.start();
    defer rig.stop();
    try shared.driverFaults(Window, .spawned);
}

test "frame loop: driver acquire and present faults reconfigure the surface and the owed frame is still presented (port only) (FrameLoop.run on the caller thread)" {
    if (gpu.impl != .port) return error.SkipZigTest;
    const rig = try Rig.start();
    defer rig.stop();
    try shared.driverFaults(Window, .caller);
}

test "frame loop: invalidate yields one forced frame from an idle loop" {
    const rig = try Rig.start();
    defer rig.stop();
    try shared.invalidates(Window, .spawned);
}

test "frame loop: invalidate yields one forced frame from an idle loop (FrameLoop.run on the caller thread)" {
    const rig = try Rig.start();
    defer rig.stop();
    try shared.invalidates(Window, .caller);
}

test "frame loop: commands, a failing tick or frame, device errors and a window sized to nothing and back" {
    const rig = try Rig.start();
    defer rig.stop();
    try shared.commandsAndErrors(Window, .spawned);
}

test "frame loop: commands, a failing tick or frame, device errors and a window sized to nothing and back (FrameLoop.run on the caller thread)" {
    const rig = try Rig.start();
    defer rig.stop();
    try shared.commandsAndErrors(Window, .caller);
}

test "frame loop: a surface that cannot be configured reports failed acquires and retries without a frame (port only)" {
    const rig = try Rig.start();
    defer rig.stop();
    try shared.unconfigurable(Window, .spawned);
}

test "frame loop: a surface that cannot be configured reports failed acquires and retries without a frame (port only) (FrameLoop.run on the caller thread)" {
    const rig = try Rig.start();
    defer rig.stop();
    try shared.unconfigurable(Window, .caller);
}

test "frame loop: a stop wakes a loop sleeping in a long idle wait" {
    const rig = try Rig.start();
    defer rig.stop();
    try shared.stopWakesIdle(Window, .spawned);
}

test "frame loop: a stop wakes a loop sleeping in a long idle wait (FrameLoop.run on the caller thread)" {
    const rig = try Rig.start();
    defer rig.stop();
    try shared.stopWakesIdle(Window, .caller);
}

test "frame loop: a callback on the loop thread can stop it (tick, frame, closure), and the run ends with stopped queued" {
    const rig = try Rig.start();
    defer rig.stop();
    try shared.quitsFromCallbacks(Window, .spawned);
}

test "frame loop: a callback on the loop thread can stop it (tick, frame, closure), and the run ends with stopped queued (FrameLoop.run on the caller thread)" {
    const rig = try Rig.start();
    defer rig.stop();
    try shared.quitsFromCallbacks(Window, .caller);
}

test "frame loop: a tick sets the poll interval in nanoseconds and the polling ticks follow it" {
    const rig = try Rig.start();
    defer rig.stop();
    try shared.pollPacing(Window, .spawned);
}

test "frame loop: a tick sets the poll interval in nanoseconds and the polling ticks follow it (FrameLoop.run on the caller thread)" {
    const rig = try Rig.start();
    defer rig.stop();
    try shared.pollPacing(Window, .caller);
}

test "frame loop: a minimised (zero-sized) window keeps ticking without rendering and its tick sees a close request" {
    const rig = try Rig.start();
    defer rig.stop();
    try shared.minimisedTicks(Window, .spawned);
}

test "frame loop: a minimised (zero-sized) window keeps ticking without rendering and its tick sees a close request (FrameLoop.run on the caller thread)" {
    const rig = try Rig.start();
    defer rig.stop();
    try shared.minimisedTicks(Window, .caller);
}

test "frame loop: run on the calling thread runs every callback there, takes work from other threads and stops from another" {
    const rig = try Rig.start();
    defer rig.stop();
    try shared.callerThread(Window);
}

/// What the frame callback clears to, as 0xRRGGBB; the test changes it between frames.
const Colour = struct {
    rgb: std.atomic.Value(u32),

    fn frame(p: ?*anyopaque, f: *frame_loop.Frame) anyerror!void {
        const self: *Colour = @ptrCast(@alignCast(p.?));
        const v = self.rgb.load(.acquire);
        const ch = struct {
            fn of(x: u32) f64 {
                return @as(f64, @floatFromInt(x & 0xff)) / 255.0;
            }
        };
        const enc = try f.device.createCommandEncoder(null);
        defer enc.deinit();
        const pass = try enc.beginRenderPass(.{ .color_attachments = &.{gpu.RenderPassColorAttachment.clear(f.view, .{ .r = ch.of(v >> 16), .g = ch.of(v >> 8), .b = ch.of(v), .a = 1 })} });
        pass.end();
        pass.deinit();
        const cb = try enc.finish();
        defer cb.deinit();
        f.queue.submit(&.{cb});
    }
};

const Resizer = struct {
    loop: *frame_loop.FrameLoop,
    fn onMetrics(ctx: ?*anyopaque, m: input.Metrics) void {
        const self: *Resizer = @ptrCast(@alignCast(ctx.?));
        self.loop.resize(m);
    }
};

/// Whether the window's four corners and its middle all show `rgb` (the screen's 24-bit pixels are stored blue first), read
/// from the server through `poke`. False when the size is not the expected one.
fn windowShows(poke: *x11.Conn, window: u32, width: u16, height: u16, rgb: u32) !bool {
    const g = try poke.geometry(window);
    if (g.width != width or g.height != height) return false;
    const px = try poke.getImage(window, 0, 0, width, height);
    defer T.allocator.free(px);
    if (px.len != @as(usize, width) * height * 4) return false;
    const want = [3]u8{ @truncate(rgb), @truncate(rgb >> 8), @truncate(rgb >> 16) }; // b, g, r
    const spots = [_][2]usize{ .{ 0, 0 }, .{ width - 1, 0 }, .{ 0, height - 1 }, .{ width - 1, height - 1 }, .{ width / 2, height / 2 } };
    for (spots) |s| {
        if (!std.mem.eql(u8, px[(s[1] * width + s[0]) * 4 ..][0..3], &want)) return false;
    }
    return true;
}

/// Pumps the window (and so its resizes into the loop) until the window shows `rgb` at `width` x `height`.
fn pumpUntilShows(w: *Window, poke: *x11.Conn, width: u16, height: u16, rgb: u32) !void {
    const t0 = sync.nowNs();
    while (sync.nowNs() - t0 < 10_000_000_000) {
        _ = w.pump();
        if (try windowShows(poke, w.child.window, width, height, rgb)) return;
        sync.sleepMs(10);
    }
    return error.NeverShown;
}

test "the loop presents to the X window: GetImage returns the cleared colour before and after a resize" {
    const rig = try Rig.start();
    defer rig.stop();
    var w = try Window.open(T.allocator, 320, 200);
    defer w.close();
    var loop: frame_loop.FrameLoop = .{};
    var hook: Resizer = .{ .loop = &loop };
    w.setMetricsHook(Resizer.onMetrics, &hook);
    const instance = try gpu.Instance.init();
    defer instance.deinit();
    const surf = try w.createSurface(instance);
    defer surf.deinit();
    const adapter = try instance.requestAdapter(.{ .backend_type = gpu.default_backend });
    defer adapter.deinit();
    const device = try adapter.requestDevice(instance, .{ .on_error = frame_loop.FrameLoop.gpuErrorCallback, .on_error_ctx = &loop });
    defer device.deinit();
    const fmt = surf.preferredFormat(adapter) orelse return error.NoFormat;
    try T.expectEqual(gpu.TextureFormat.bgra8_unorm, fmt);

    var colour: Colour = .{ .rgb = .init(0x336699) };
    loop.init(.{ .surface = surf, .device = device, .format = fmt, .metrics = w.metrics(), .on_frame = Colour.frame, .userdata = &colour, .input = w.queue() });
    try loop.start();
    defer loop.stop();

    try pumpUntilShows(&w, &rig.poke, 320, 200, 0x336699);
    colour.rgb.store(0xCC6633, .release);
    w.resize(400, 240);
    try pumpUntilShows(&w, &rig.poke, 400, 240, 0xCC6633);
    w.resize(260, 180);
    colour.rgb.store(0x3399CC, .release);
    try pumpUntilShows(&w, &rig.poke, 260, 180, 0x3399CC);

    var errors: usize = 0;
    while (loop.pollEvent()) |ev| switch (ev) {
        .frame_error, .gpu_error => errors += 1,
        else => {},
    };
    try T.expectEqual(@as(usize, 0), errors);
}

test "an iconified (unmapped) window stops the loop presenting, and mapping it presents again" {
    const rig = try Rig.start();
    defer rig.stop();
    var w = try Window.open(T.allocator, 320, 200);
    defer w.close();
    var loop: frame_loop.FrameLoop = .{};
    var hook: Resizer = .{ .loop = &loop };
    w.setMetricsHook(Resizer.onMetrics, &hook);
    const instance = try gpu.Instance.init();
    defer instance.deinit();
    const surf = try w.createSurface(instance);
    defer surf.deinit();
    const adapter = try instance.requestAdapter(.{ .backend_type = gpu.default_backend });
    defer adapter.deinit();
    const device = try adapter.requestDevice(instance, .{ .on_error = frame_loop.FrameLoop.gpuErrorCallback, .on_error_ctx = &loop });
    defer device.deinit();
    const fmt = surf.preferredFormat(adapter) orelse return error.NoFormat;

    var colour: Colour = .{ .rgb = .init(0x336699) };
    loop.init(.{ .surface = surf, .device = device, .format = fmt, .metrics = w.metrics(), .on_frame = Colour.frame, .userdata = &colour, .input = w.queue() });
    try loop.start();
    defer loop.stop();
    try pumpUntilShows(&w, &rig.poke, 320, 200, 0x336699);

    try rig.poke.unmapWindow(w.host.window);
    try rig.poke.sync();
    const t0 = sync.nowNs();
    while (w.metrics().width != 0 and sync.nowNs() - t0 < 10_000_000_000) {
        _ = w.pump();
        sync.sleepMs(5);
    }
    try T.expectEqual(@as(u32, 0), w.metrics().width);
    sync.sleepMs(100); // a frame in flight finishes
    const frames = loop.frameCount();
    colour.rgb.store(0xCC6633, .release);
    loop.invalidate(); // owes a frame, which a hidden window cannot take
    sync.sleepMs(300);
    try T.expectEqual(frames, loop.frameCount());

    try rig.poke.mapWindow(w.host.window);
    try rig.poke.sync();
    try pumpUntilShows(&w, &rig.poke, 320, 200, 0xCC6633);
    try T.expect(loop.frameCount() > frames);
}

test "an Expose that the damage hook turns into invalidate repaints an idle loop" {
    const rig = try Rig.start();
    defer rig.stop();
    var w = try Window.open(T.allocator, 160, 120);
    defer w.close();
    var loop: frame_loop.FrameLoop = .{};
    var hook: Resizer = .{ .loop = &loop };
    w.setMetricsHook(Resizer.onMetrics, &hook);
    const Damage = struct {
        fn onDamage(ctx: ?*anyopaque) void {
            const l: *frame_loop.FrameLoop = @ptrCast(@alignCast(ctx.?));
            l.invalidate();
        }
    };
    w.child.setDamageHook(Damage.onDamage, &loop);
    const instance = try gpu.Instance.init();
    defer instance.deinit();
    const surf = try w.createSurface(instance);
    defer surf.deinit();
    const adapter = try instance.requestAdapter(.{ .backend_type = gpu.default_backend });
    defer adapter.deinit();
    const device = try adapter.requestDevice(instance, .{ .on_error = frame_loop.FrameLoop.gpuErrorCallback, .on_error_ctx = &loop });
    defer device.deinit();
    const fmt = surf.preferredFormat(adapter) orelse return error.NoFormat;

    var gate: shared.DirtyGate = .{};
    loop.init(.{ .surface = surf, .device = device, .format = fmt, .metrics = w.metrics(), .on_frame = shared.DirtyGate.frame, .on_tick = shared.DirtyGate.tick, .userdata = &gate, .input = w.queue(), .idle_ms = 60_000 });
    try loop.start();
    defer loop.stop();
    try T.expect(shared.waitFrames(&loop, 1, 10_000));
    _ = w.pump(); // the Expose the mapping caused, and whatever frames that owed
    const before = try shared.settle(&loop, 10_000);

    // A damaged window with an idle tick: only the Expose can make the loop draw.
    const expose = x11.exposeEvent(w.child.window, 0, 0, 160, 120, 0);
    try rig.poke.sendEvent(w.child.window, false, 0, &expose);
    try rig.poke.sync();
    const t0 = sync.nowNs();
    while (sync.nowNs() - t0 < 10_000_000_000 and loop.frameCount() == before) {
        w.host.wait(20);
        _ = w.pump();
    }
    try T.expectEqual(before + 1, try shared.settle(&loop, 10_000));
}

test "createSurface without libxcb is CreateFailed, and the window works on" {
    const rig = try Rig.start();
    defer rig.stop();
    var w = try Window.open(T.allocator, 100, 80);
    defer w.close();
    const instance = try gpu.Instance.init();
    defer instance.deinit();
    const saved = xcb.library_name;
    defer xcb.library_name = saved;
    xcb.library_name = "libxcb-wgz-not-there.so.0";
    try T.expectError(error.CreateFailed, w.createSurface(instance));
    try T.expect(w.pump());
    xcb.library_name = saved;
    const surf = try w.createSurface(instance); // the library is there again: the same child takes a surface now
    surf.deinit();
}

test "createSurface with no server to reach is CreateFailed" {
    const rig = try Rig.start();
    defer rig.stop();
    var w = try Window.open(T.allocator, 100, 80);
    defer w.close();
    const instance = try gpu.Instance.init();
    defer instance.deinit();
    // The window exists, but the display the child was told to open its surface connection on has nothing listening (a TCP
    // port on the loopback; a stopped Xvfb's number could be taken by another server at once).
    T.allocator.free(w.child.display.?);
    w.child.display = try T.allocator.dupeSentinel(u8, "127.0.0.1:50", 0);
    try T.expectError(error.CreateFailed, w.createSurface(instance));
}

test "a foreign parent's child given no display name opens the surface's connection where DISPLAY led when it was made" {
    const rig = try Rig.start();
    defer rig.stop();
    const parent = try rig.poke.allocId();
    try rig.poke.createWindow(.{ .id = parent, .parent = rig.poke.setup.root, .width = 60, .height = 40 });
    try rig.poke.mapWindow(parent);
    try rig.poke.sync();
    const child = try win.ChildWindow.create(T.allocator, .{ .x11 = .{ .window = parent } }, .{ .width = 60, .height = 40 });
    defer child.destroy();
    xvfb.clearDisplay(); // DISPLAY changes after the window was made
    const instance = try gpu.Instance.init();
    defer instance.deinit();
    const surf = try child.createSurface(instance);
    surf.deinit();
}

test "a foreign parent's child opens the surface's connection on the display it was given, and drains it when pumped" {
    const rig = try Rig.start();
    defer rig.stop();
    const parent = try rig.poke.allocId();
    try rig.poke.createWindow(.{ .id = parent, .parent = rig.poke.setup.root, .width = 120, .height = 90 });
    try rig.poke.mapWindow(parent);
    try rig.poke.sync();
    xvfb.clearDisplay(); // only the name given to the child can find the server now
    const child = try win.ChildWindow.create(T.allocator, .{ .x11 = .{ .display = rig.srv.display(), .window = parent } }, .{ .width = 120, .height = 90 });
    defer child.destroy();
    const instance = try gpu.Instance.init();
    defer instance.deinit();
    const surf = try child.createSurface(instance);
    defer surf.deinit();
    try T.expect(child.pump());
    try T.expect(child.surface_conn != null);
    try T.expectEqual(@as(c_int, 0), child.surface_conn.?.has_error(child.surface_conn.?.conn));
}
