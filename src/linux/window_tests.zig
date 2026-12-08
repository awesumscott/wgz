//! Tests of the Linux windows against an Xvfb of the test's own: size, metrics, the scale from `Xft.dpi`, close requests,
//! `wait` and `wake`, damage, the title, children of foreign windows, failures.
const std = @import("std");
const linux = std.os.linux;
const input = @import("wgz_input");
const x11 = @import("x11.zig");
const xt = @import("testing.zig");
const win = @import("window.zig");
const sync = @import("wgz_input").sync;
const T = std.testing;

const HostWindow = win.HostWindow;
const ChildWindow = win.ChildWindow;

const no_auth = "/nonexistent/Xauthority";

const Rig = xt.Rig;

fn pumpWhile(host: *HostWindow, comptime Ctx: type, ctx: Ctx, comptime pending: fn (Ctx) bool) !void {
    var tries: usize = 0;
    while (pending(ctx)) : (tries += 1) {
        if (tries > 200) return error.TimedOut;
        host.wait(20);
        _ = host.pump();
    }
}

const Seen = struct {
    metrics_calls: usize = 0,
    last: input.Metrics = .{ .width = 0, .height = 0 },
    damage_calls: usize = 0,

    fn onMetrics(ctx: ?*anyopaque, m: input.Metrics) void {
        const self: *Seen = @ptrCast(@alignCast(ctx.?));
        self.metrics_calls += 1;
        self.last = m;
    }
    fn onDamage(ctx: ?*anyopaque) void {
        const self: *Seen = @ptrCast(@alignCast(ctx.?));
        self.damage_calls += 1;
    }
};

fn drain(child: *ChildWindow, out: []input.InputEvent) usize {
    return child.input.drain(out);
}

test "a hidden host and child report their size" {
    const rig = try Rig.start(.{});
    defer rig.stop();
    try rig.poke.changeWindowAttributes(rig.poke.setup.root, .{ .event_mask = x11.mask.substructure_notify });
    try rig.poke.sync();

    const host = try HostWindow.create(T.allocator, "hidden", 640, 480, false, .auto);
    defer host.destroy();
    const child = try ChildWindow.create(T.allocator, .{ .host = host }, .{});
    defer child.destroy();
    host.attach(child);

    const m = child.metrics();
    try T.expectEqual(@as(u32, 640), m.width);
    try T.expectEqual(@as(u32, 480), m.height);
    try T.expectEqual(@as(f32, 1.0), m.scale);
    var evs: [4]input.InputEvent = undefined;
    try T.expectEqual(@as(usize, 1), drain(child, &evs));
    try T.expectEqual(@as(u32, 640), evs[0].metrics.width);

    // The server agrees, and nothing was mapped on the root: the host is hidden.
    const g = try rig.poke.geometry(host.window);
    try T.expectEqual(@as(u16, 640), g.width);
    try T.expectEqual(@as(u16, 480), g.height);
    const cg = try rig.poke.geometry(child.window);
    try T.expectEqual(@as(u16, 640), cg.width);
    try T.expectEqual(@as(u16, 480), cg.height);
    try rig.poke.sync();
    while (rig.poke.nextEvent()) |e| try T.expect(e != .map);
}

test "a new host's state starts from its defaults: not focused, not unmapped, at the origin" {
    const rig = try Rig.start(.{});
    defer rig.stop();
    const host = try HostWindow.create(T.allocator, "fresh", 64, 48, false, .auto);
    defer host.destroy();
    try T.expect(!host.focused);
    try T.expect(!host.unmapped);
    try T.expectEqual(@as(i16, 0), host.x);
    try T.expectEqual(@as(i16, 0), host.y);
}

test "a visible host is mapped" {
    const rig = try Rig.start(.{});
    defer rig.stop();
    try rig.poke.changeWindowAttributes(rig.poke.setup.root, .{ .event_mask = x11.mask.substructure_notify });
    try rig.poke.sync();
    const host = try HostWindow.create(T.allocator, "visible", 200, 100, true, .x11);
    defer host.destroy();
    try rig.poke.sync();
    var mapped = false;
    while (rig.poke.nextEvent()) |e| if (e == .map and e.map.window == host.window) {
        mapped = true;
    };
    try T.expect(mapped);
}

/// Pumps `host` until `seen` has had `calls` metrics hook calls.
fn pumpForMetrics(host: *HostWindow, seen: *const Seen, calls: usize) !void {
    var tries: usize = 0;
    while (seen.metrics_calls < calls) : (tries += 1) {
        if (tries > 200) return error.TimedOut;
        host.wait(20);
        _ = host.pump();
    }
}

test "a window being created and mapped for the first time is not reported hidden" {
    const rig = try Rig.start(.{});
    defer rig.stop();
    const host = try HostWindow.create(T.allocator, "t", 320, 240, true, .auto);
    defer host.destroy();
    const child = try ChildWindow.create(T.allocator, .{ .host = host }, .{});
    defer child.destroy();
    var seen: Seen = .{};
    child.setMetricsHook(Seen.onMetrics, &seen);
    host.attach(child);
    try rig.poke.sync();
    for (0..3) |_| {
        host.wait(10);
        _ = host.pump();
    }
    // Whatever the creation published, none of it was a hidden window.
    var evs: [8]input.InputEvent = undefined;
    for (evs[0..drain(child, &evs)]) |e| try T.expect(e.metrics.width != 0);
    try T.expect(seen.metrics_calls >= 1);
    try T.expectEqual(@as(u32, 320), seen.last.width);
    try T.expectEqual(@as(u32, 320), child.metrics().width);
    try T.expectEqual(@as(u32, 240), child.metrics().height);
}

test "an unmapped host is a zero-size metrics event and hook call, and mapping it restores the size, including one changed meanwhile" {
    const rig = try Rig.start(.{});
    defer rig.stop();
    try rig.setResources("Xft.dpi: 144\n");
    const host = try HostWindow.create(T.allocator, "t", 320, 240, true, .auto);
    defer host.destroy();
    const child = try ChildWindow.create(T.allocator, .{ .host = host }, .{});
    defer child.destroy();
    var seen: Seen = .{};
    child.setMetricsHook(Seen.onMetrics, &seen);
    host.attach(child);
    var evs: [8]input.InputEvent = undefined;
    _ = drain(child, &evs);
    seen = .{};

    try rig.poke.unmapWindow(host.window);
    try rig.poke.sync();
    try pumpForMetrics(host, &seen, 1);
    try T.expectEqual(@as(usize, 1), seen.metrics_calls);
    try T.expectEqual(input.Metrics{ .width = 0, .height = 0, .scale = 1.5 }, seen.last);
    try T.expectEqual(input.Metrics{ .width = 0, .height = 0, .scale = 1.5 }, child.metrics());
    try T.expectEqual(@as(usize, 1), drain(child, &evs));
    try T.expectEqual(@as(u32, 0), evs[0].metrics.width);

    // A resize while hidden is remembered, not reported; a second unmap changes nothing.
    host.resizeClient(400, 300);
    try T.expectEqual(@as(usize, 1), seen.metrics_calls);
    try T.expectEqual(@as(u32, 0), child.metrics().width);
    try rig.poke.unmapWindow(host.window);
    try rig.poke.sync();
    for (0..2) |_| {
        host.wait(10);
        _ = host.pump();
    }
    try T.expectEqual(@as(usize, 1), seen.metrics_calls);

    try rig.poke.mapWindow(host.window);
    try rig.poke.sync();
    try pumpForMetrics(host, &seen, 2);
    try T.expectEqual(input.Metrics{ .width = 400, .height = 300, .scale = 1.5 }, seen.last);
    try T.expectEqual(input.Metrics{ .width = 400, .height = 300, .scale = 1.5 }, child.metrics());
    try T.expectEqual(@as(usize, 1), drain(child, &evs));
    try T.expectEqual(@as(u32, 400), evs[0].metrics.width);
}

test "a child unmapped on its own is hidden too, and stays hidden until both it and its host are mapped" {
    const rig = try Rig.start(.{});
    defer rig.stop();
    const host = try HostWindow.create(T.allocator, "t", 320, 240, true, .auto);
    defer host.destroy();
    const child = try ChildWindow.create(T.allocator, .{ .host = host }, .{});
    defer child.destroy();
    var seen: Seen = .{};
    child.setMetricsHook(Seen.onMetrics, &seen);
    host.attach(child);
    seen = .{};

    try rig.poke.unmapWindow(child.window);
    try rig.poke.sync();
    try pumpForMetrics(host, &seen, 1);
    try T.expectEqual(@as(u32, 0), child.metrics().width);

    try rig.poke.unmapWindow(host.window);
    try rig.poke.mapWindow(child.window);
    try rig.poke.sync();
    for (0..3) |_| {
        host.wait(10);
        _ = host.pump();
    }
    try T.expectEqual(@as(usize, 1), seen.metrics_calls); // the host is still unmapped

    try rig.poke.mapWindow(host.window);
    try rig.poke.sync();
    try pumpForMetrics(host, &seen, 2);
    try T.expectEqual(@as(u32, 320), child.metrics().width);
    try T.expectEqual(@as(u32, 240), child.metrics().height);
}

test "a foreign child follows its own unmap and map, and a resize while unmapped waits" {
    const rig = try Rig.start(.{});
    defer rig.stop();
    const parent = try rig.poke.allocId();
    try rig.poke.createWindow(.{ .id = parent, .parent = rig.poke.setup.root, .width = 200, .height = 100 });
    try rig.poke.sync();
    const child = try ChildWindow.create(T.allocator, .{ .x11 = .{ .display = rig.srv.display(), .window = parent } }, .{ .width = 200, .height = 100 });
    defer child.destroy();
    var seen: Seen = .{};
    child.setMetricsHook(Seen.onMetrics, &seen);
    var pfd = [_]linux.pollfd{.{ .fd = child.fd(), .events = linux.POLL.IN }};

    try rig.poke.unmapWindow(child.window);
    try rig.poke.sync();
    try T.expect(linux.poll(&pfd, 1, 5000) == 1);
    try T.expect(child.pump());
    try T.expectEqual(@as(usize, 1), seen.metrics_calls);
    try T.expectEqual(@as(u32, 0), child.metrics().height);

    child.setBounds(0, 0, 150, 80);
    try rig.poke.mapWindow(child.window);
    try rig.poke.sync();
    while (seen.metrics_calls < 2) {
        try T.expect(linux.poll(&pfd, 1, 5000) == 1);
        try T.expect(child.pump());
    }
    try T.expectEqual(@as(u32, 150), child.metrics().width);
    try T.expectEqual(@as(u32, 80), child.metrics().height);
}

test "the child sits at its options' place and size, clamped to what X can say" {
    const rig = try Rig.start(.{});
    defer rig.stop();
    const host = try HostWindow.create(T.allocator, "t", 300, 200, false, .auto);
    defer host.destroy();
    const child = try ChildWindow.create(T.allocator, .{ .host = host }, .{ .x = 5, .y = 6, .width = 30, .height = 40 });
    defer child.destroy();
    const g = try rig.poke.geometry(child.window);
    try T.expectEqual(x11.Geometry{ .x = 5, .y = 6, .width = 30, .height = 40, .depth = 24 }, g);
    try T.expectEqual(@as(u32, 30), child.metrics().width);

    child.setBounds(-100000, 100000, 0, 0);
    try host.conn.sync();
    const h = try rig.poke.geometry(child.window);
    try T.expectEqual(@as(u16, 1), h.width);
    try T.expectEqual(@as(u16, 1), h.height);

    const huge = try ChildWindow.create(T.allocator, .{ .host = host }, .{ .x = -100000, .y = 100000, .width = 0, .height = 100000 });
    defer huge.destroy();
    const k = try rig.poke.geometry(huge.window);
    try T.expectEqual(@as(i16, -32768), k.x);
    try T.expectEqual(@as(i16, 32767), k.y);
    try T.expectEqual(@as(u16, 1), k.width);
    try T.expectEqual(@as(u16, 65535), k.height);
}

test "resizeClient produces one metrics event and one hook call with the new size" {
    const rig = try Rig.start(.{});
    defer rig.stop();
    const host = try HostWindow.create(T.allocator, "t", 320, 240, false, .auto);
    defer host.destroy();
    const child = try ChildWindow.create(T.allocator, .{ .host = host }, .{});
    defer child.destroy();
    var seen: Seen = .{};
    child.setMetricsHook(Seen.onMetrics, &seen);
    host.attach(child);
    var evs: [8]input.InputEvent = undefined;
    _ = drain(child, &evs);
    seen = .{};

    host.resizeClient(400, 300);
    _ = host.pump();
    try T.expectEqual(@as(usize, 1), seen.metrics_calls);
    try T.expectEqual(@as(u32, 400), seen.last.width);
    try T.expectEqual(@as(u32, 300), seen.last.height);
    try T.expectEqual(@as(usize, 1), drain(child, &evs));
    try T.expectEqual(input.Metrics{ .width = 400, .height = 300, .scale = 1.0 }, evs[0].metrics);
    try T.expectEqual(@as(u32, 400), child.metrics().width);
    try T.expectEqual(@as(u32, 400), host.width);
    const g = try rig.poke.geometry(host.window);
    try T.expectEqual(@as(u16, 400), g.width);

    // The same size again changes nothing, and zero is one pixel.
    host.resizeClient(400, 300);
    try T.expectEqual(@as(usize, 1), seen.metrics_calls);
    host.resizeClient(0, 0);
    try T.expectEqual(@as(u32, 1), child.metrics().width);

    // A hook that was cleared is not called.
    child.setMetricsHook(null, null);
    host.resizeClient(50, 60);
    try T.expectEqual(@as(usize, 2), seen.metrics_calls);
    try T.expectEqual(@as(u32, 50), child.metrics().width);
}

test "Xft.dpi in RESOURCE_MANAGER sets the scale, at creation and when it changes" {
    const rig = try Rig.start(.{});
    defer rig.stop();
    try rig.setResources("Xft.antialias: 1\nXft.dpi:\t144\n");
    const host = try HostWindow.create(T.allocator, "t", 100, 100, false, .auto);
    defer host.destroy();
    const child = try ChildWindow.create(T.allocator, .{ .host = host }, .{ .width = 100, .height = 100 });
    defer child.destroy();
    var seen: Seen = .{};
    child.setMetricsHook(Seen.onMetrics, &seen);
    try T.expectEqual(@as(f32, 1.5), child.metrics().scale);

    try rig.setResources("Xft.dpi: 192\n");
    const C = struct {
        fn pending(c: *ChildWindow) bool {
            return c.metrics().scale != 2.0;
        }
    };
    try pumpWhile(host, *ChildWindow, child, C.pending);
    try T.expectEqual(@as(usize, 1), seen.metrics_calls);
    try T.expectEqual(input.Metrics{ .width = 100, .height = 100, .scale = 2.0 }, seen.last);
    var evs: [4]input.InputEvent = undefined;
    try T.expectEqual(@as(usize, 1), drain(child, &evs));
    try T.expectEqual(@as(f32, 2.0), evs[0].metrics.scale);

    // A change that leaves the scale alone is no event; so is a change of another root property.
    try rig.setResources("Xft.dpi: 192\n! changed\n");
    try rig.poke.changeProperty(rig.poke.setup.root, x11.atom.CARDINAL, x11.atom.CARDINAL, 32, .replace, &.{ 0, 0, 0, 0 });
    try rig.poke.sync();
    host.wait(100);
    _ = host.pump();
    try T.expectEqual(@as(usize, 1), seen.metrics_calls);
    // Removing the setting is scale 1.
    try rig.setResources("*foreground: black\n");
    const D = struct {
        fn pending(c: *ChildWindow) bool {
            return c.metrics().scale != 1.0;
        }
    };
    try pumpWhile(host, *ChildWindow, child, D.pending);
    try T.expectEqual(@as(usize, 2), seen.metrics_calls);
}

test "a WM_DELETE_WINDOW message is a close request: pump stays true and the window survives until the host closes it" {
    const rig = try Rig.start(.{});
    defer rig.stop();
    const host = try HostWindow.create(T.allocator, "t", 100, 100, false, .auto);
    defer host.destroy();
    try T.expect(host.pump());
    try T.expect(!host.takeCloseRequest());
    const protocols = try rig.atom("WM_PROTOCOLS");
    const delete = try rig.atom("WM_DELETE_WINDOW");
    // Another protocol, the delete atom as a message type, and a message for another window are not a close request.
    const other = x11.clientMessageEvent(host.window, protocols, .{ 99999, 0, 0, 0, 0 });
    try rig.poke.sendEvent(host.window, false, 0, &other);
    const unrelated = x11.clientMessageEvent(host.window, delete, .{ delete, 0, 0, 0, 0 });
    try rig.poke.sendEvent(host.window, false, 0, &unrelated);
    try rig.poke.sync();
    host.wait(200);
    try T.expect(host.pump());
    try T.expect(!host.takeCloseRequest());
    try rig.requestClose(host.window);
    host.wait(5000);
    // Delivered, and ignored: the host keeps pumping and the server still has the window.
    try T.expect(host.pump());
    try T.expect(host.takeCloseRequest());
    try T.expect(!host.takeCloseRequest());
    try T.expect(host.pump());
    _ = try rig.poke.geometry(host.window);
    // Two requests before one take are one request.
    try rig.requestClose(host.window);
    try rig.requestClose(host.window);
    host.wait(5000);
    try T.expect(host.pump());
    try T.expect(host.takeCloseRequest());
    try T.expect(!host.takeCloseRequest());
}

test "accepting a close request: close destroys the window, pump is false, and the child and host go on to destroy cleanly" {
    const rig = try Rig.start(.{});
    defer rig.stop();
    const host = try HostWindow.create(T.allocator, "t", 100, 100, false, .auto);
    defer host.destroy();
    const child = try ChildWindow.create(T.allocator, .{ .host = host }, .{});
    defer child.destroy();
    host.attach(child);
    try rig.requestClose(host.window);
    host.wait(5000);
    try T.expect(host.pump());
    try T.expect(host.takeCloseRequest());
    host.close();
    try T.expect(!host.pump());
    try T.expect(!host.pump());
    try host.conn.sync(); // the server has handled the destroy before the other connection asks
    try T.expectError(error.RequestFailed, rig.poke.geometry(host.window));
    host.close(); // closing twice is harmless
}

test "a close request is also an event in the child's queue, after the input before it, and wakes the waker" {
    const rig = try Rig.start(.{});
    defer rig.stop();
    const host = try HostWindow.create(T.allocator, "t", 100, 100, false, .auto);
    defer host.destroy();
    // No child yet: only the flag.
    try rig.requestClose(host.window);
    host.wait(5000);
    try T.expect(host.pump());
    try T.expect(host.takeCloseRequest());
    // Only the attached child (the last attached) gets the event.
    const first = try ChildWindow.create(T.allocator, .{ .host = host }, .{});
    defer first.destroy();
    host.attach(first);
    const child = try ChildWindow.create(T.allocator, .{ .host = host }, .{});
    defer child.destroy();
    host.attach(child);
    var waker: sync.Waker = .{};
    child.input.setWaker(&waker);
    while (child.input.pop()) |_| {}
    while (first.input.pop()) |_| {}
    _ = waker.waitMs(0);
    try T.expect(child.input.push(.{ .text = 'x' }));
    _ = waker.waitMs(0);
    try rig.requestClose(host.window);
    host.wait(5000);
    try T.expect(host.pump());
    try T.expect(waker.waitMs(0));
    try T.expect(child.input.pop().? == .text);
    try T.expect(child.input.pop().? == .close_request);
    try T.expect(child.input.pop() == null);
    try T.expect(first.input.pop() == null);
    try T.expect(host.takeCloseRequest()); // the flag too
}

const Closer = struct {
    rig: *Rig,
    window: u32,
    sent_at: std.atomic.Value(i64) = .init(0),

    fn run(self: *Closer) void {
        std.Io.sleep(T.io, .fromMilliseconds(50), .awake) catch {};
        self.sent_at.store(@intCast(nowNs()), .release);
        self.rig.requestClose(self.window) catch {};
    }
};

test "wait returns when a close request arrives from the server" {
    const rig = try Rig.start(.{});
    defer rig.stop();
    const host = try HostWindow.create(T.allocator, "t", 100, 100, false, .auto);
    defer host.destroy();
    var c: Closer = .{ .rig = rig, .window = host.window };
    const t = try std.Thread.spawn(.{}, Closer.run, .{&c});
    host.wait(10_000);
    const end: i64 = @intCast(nowNs());
    t.join();
    // Woken by the message, not the 10 s timeout; counted from the send, so a slow thread start under load cannot fail it.
    try T.expect(end - c.sent_at.load(.acquire) < 5000 * std.time.ns_per_ms);
    try T.expect(host.pump());
    try T.expect(host.takeCloseRequest());
}

test "a ping from the window manager is sent back to the root window" {
    const rig = try Rig.start(.{});
    defer rig.stop();
    // Be the window manager: redirect on the root.
    try rig.poke.changeWindowAttributes(rig.poke.setup.root, .{ .event_mask = x11.mask.substructure_redirect | x11.mask.substructure_notify });
    try rig.poke.sync();
    const host = try HostWindow.create(T.allocator, "t", 100, 100, false, .auto);
    defer host.destroy();
    const protocols = try rig.atom("WM_PROTOCOLS");
    const ping = try rig.atom("_NET_WM_PING");
    const msg = x11.clientMessageEvent(host.window, protocols, .{ ping, 777, host.window, 0, 0 });
    try rig.poke.sendEvent(host.window, false, 0, &msg);
    try rig.poke.sync();
    host.wait(5000);
    try T.expect(host.pump());
    try host.conn.sync(); // the server has the reply before the other connection asks
    try rig.poke.sync();
    var got = false;
    while (rig.poke.nextEvent()) |e| if (e == .client_message and e.client_message.type == protocols) {
        got = true;
        try T.expectEqual(rig.poke.setup.root, e.client_message.window);
        try T.expectEqual(ping, std.mem.readInt(u32, e.client_message.data[0..4], .little));
        try T.expectEqual(@as(u32, 777), std.mem.readInt(u32, e.client_message.data[4..8], .little));
        try T.expectEqual(host.window, std.mem.readInt(u32, e.client_message.data[8..12], .little));
    };
    try T.expect(got);
}

fn nowNs() i96 {
    return std.Io.Clock.awake.now(T.io).nanoseconds;
}

const Waker = struct {
    host: *HostWindow,
    woke_at: std.atomic.Value(i64) = .init(0),

    fn run(self: *Waker) void {
        std.Io.sleep(T.io, .fromMilliseconds(40), .awake) catch {};
        self.woke_at.store(@intCast(nowNs()), .release);
        self.host.wake();
    }
};

test "wake from a second thread ends a long wait promptly" {
    const rig = try Rig.start(.{});
    defer rig.stop();
    const host = try HostWindow.create(T.allocator, "t", 100, 100, false, .auto);
    defer host.destroy();
    var w: Waker = .{ .host = host };
    const t = try std.Thread.spawn(.{}, Waker.run, .{&w});
    host.wait(10_000);
    const end: i64 = @intCast(nowNs());
    t.join();
    const woke = w.woke_at.load(.acquire);
    try T.expect(woke != 0);
    try T.expect(end - woke < 5000 * std.time.ns_per_ms); // woken, not slept the 10 s: loose enough for a loaded machine
}

test "wait: a wake before it is not lost, a timeout returns, pending events end it at once" {
    const rig = try Rig.start(.{});
    defer rig.stop();
    const host = try HostWindow.create(T.allocator, "t", 100, 100, false, .auto);
    defer host.destroy();
    host.wake();
    host.wake();
    var start = nowNs();
    host.wait(10_000);
    try T.expect(nowNs() - start < 1000 * std.time.ns_per_ms);
    // Both wakes were one wake: the next wait really waits.
    start = nowNs();
    host.wait(60);
    try T.expect(nowNs() - start >= 50 * std.time.ns_per_ms);

    // An event the server sent ends a wait, and one already read does without polling.
    const child = try ChildWindow.create(T.allocator, .{ .host = host }, .{});
    defer child.destroy();
    host.attach(child);
    const ev = x11.exposeEvent(child.window, 0, 0, 1, 1, 0);
    try rig.poke.sendEvent(child.window, false, 0, &ev);
    try rig.poke.sendEvent(child.window, false, 0, &ev);
    try rig.poke.sync();
    start = nowNs();
    host.wait(10_000);
    try T.expect(nowNs() - start < 1000 * std.time.ns_per_ms);
    try host.conn.sync(); // reads both into the queue, handling none
    start = nowNs();
    host.wait(10_000);
    try T.expect(nowNs() - start < 100 * std.time.ns_per_ms);
    var seen: Seen = .{};
    child.setDamageHook(Seen.onDamage, &seen);
    try T.expect(host.pump());
    try T.expectEqual(@as(usize, 2), seen.damage_calls);
}

test "an Expose calls the damage hook once its series ends, only for the child" {
    const rig = try Rig.start(.{});
    defer rig.stop();
    const host = try HostWindow.create(T.allocator, "t", 100, 100, false, .auto);
    defer host.destroy();
    const child = try ChildWindow.create(T.allocator, .{ .host = host }, .{});
    defer child.destroy();
    host.attach(child);
    var seen: Seen = .{};
    child.setDamageHook(Seen.onDamage, &seen);

    const more = x11.exposeEvent(child.window, 0, 0, 1, 1, 2);
    try rig.poke.sendEvent(child.window, false, 0, &more);
    const hostexp = x11.exposeEvent(host.window, 0, 0, 1, 1, 0);
    try rig.poke.sendEvent(host.window, false, 0, &hostexp);
    try rig.poke.sync();
    host.wait(2000);
    _ = host.pump();
    try T.expectEqual(@as(usize, 0), seen.damage_calls);
    const last = x11.exposeEvent(child.window, 0, 0, 1, 1, 0);
    try rig.poke.sendEvent(child.window, false, 0, &last);
    try rig.poke.sync();
    const C = struct {
        fn pending(s: *Seen) bool {
            return s.damage_calls == 0;
        }
    };
    try pumpWhile(host, *Seen, &seen, C.pending);
    try T.expectEqual(@as(usize, 1), seen.damage_calls);

    // With no hook set an Expose is dropped.
    child.setDamageHook(null, null);
    try rig.poke.sendEvent(child.window, false, 0, &last);
    try rig.poke.sync();
    host.wait(2000);
    try T.expect(host.pump());
    try T.expectEqual(@as(usize, 1), seen.damage_calls);
}

fn stringProperty(rig: *Rig, window: u32, name: []const u8) ![]u8 {
    const a = try rig.atom(name);
    const p = try rig.poke.property(window, a);
    return p.value;
}

test "the window has its title, class, protocols and process set for a window manager" {
    const rig = try Rig.start(.{});
    defer rig.stop();
    const host = try HostWindow.create(T.allocator, "Grüße, 世界", 100, 100, false, .auto);
    defer host.destroy();
    const name = try stringProperty(rig, host.window, "_NET_WM_NAME");
    defer T.allocator.free(name);
    try T.expectEqualStrings("Grüße, 世界", name);
    const old = try rig.poke.property(host.window, x11.atom.WM_NAME);
    defer T.allocator.free(old.value);
    try T.expectEqualStrings("Grüße, 世界", old.value);

    host.setTitle("second");
    try host.conn.sync();
    const name2 = try stringProperty(rig, host.window, "_NET_WM_NAME");
    defer T.allocator.free(name2);
    try T.expectEqualStrings("second", name2);

    const class = try rig.poke.property(host.window, x11.atom.WM_CLASS);
    defer T.allocator.free(class.value);
    try T.expectEqualStrings("wgz\x00Wgz\x00", class.value);

    const protocols = try stringProperty(rig, host.window, "WM_PROTOCOLS");
    defer T.allocator.free(protocols);
    try T.expectEqual(@as(usize, 8), protocols.len);
    try T.expectEqual(try rig.atom("WM_DELETE_WINDOW"), std.mem.readInt(u32, protocols[0..4], .little));
    try T.expectEqual(try rig.atom("_NET_WM_PING"), std.mem.readInt(u32, protocols[4..8], .little));

    const pid = try stringProperty(rig, host.window, "_NET_WM_PID");
    defer T.allocator.free(pid);
    try T.expectEqual(@as(u32, @intCast(linux.getpid())), std.mem.readInt(u32, pid[0..4], .little));

    var host_buf: [64]u8 = undefined;
    const machine = try rig.poke.property(host.window, x11.atom.WM_CLIENT_MACHINE);
    defer T.allocator.free(machine.value);
    try T.expectEqualStrings(x11.hostName(&host_buf), machine.value);
}

test "a title too long for one property is cut at a codepoint boundary" {
    const rig = try Rig.start(.{});
    defer rig.stop();
    const host = try HostWindow.create(T.allocator, "t", 100, 100, false, .auto);
    defer host.destroy();
    // One ASCII byte then 3000 two-byte characters: byte 4096 is the second byte of a character.
    var long: [6001]u8 = undefined;
    long[0] = 'a';
    for (0..3000) |i| @memcpy(long[1 + i * 2 ..][0..2], "é");
    host.setTitle(&long);
    try host.conn.sync();
    const name = try stringProperty(rig, host.window, "_NET_WM_NAME");
    defer T.allocator.free(name);
    try T.expectEqual(@as(usize, 4095), name.len);
    try T.expect(std.unicode.utf8ValidateSlice(name));
    host.setTitle("");
    try host.conn.sync();
    const empty = try stringProperty(rig, host.window, "_NET_WM_NAME");
    defer T.allocator.free(empty);
    try T.expectEqual(@as(usize, 0), empty.len);
}

test "a child of a foreign window has a connection of its own, which it pumps" {
    const rig = try Rig.start(.{});
    defer rig.stop();
    const parent = try rig.poke.allocId();
    try rig.poke.createWindow(.{ .id = parent, .parent = rig.poke.setup.root, .width = 200, .height = 100 });
    try rig.poke.sync();

    const child = try ChildWindow.create(T.allocator, .{ .x11 = .{ .display = rig.srv.display(), .window = parent } }, .{ .width = 200, .height = 100 });
    defer child.destroy();
    var seen: Seen = .{};
    child.setMetricsHook(Seen.onMetrics, &seen);
    child.setDamageHook(Seen.onDamage, &seen);
    try T.expect(child.pump());
    try T.expect(child.fd() >= 0);
    try T.expectEqual(@as(f32, 1.0), child.metrics().scale);

    child.setBounds(0, 0, 150, 80);
    var pfd = [_]linux.pollfd{.{ .fd = child.fd(), .events = linux.POLL.IN }};
    try T.expect(linux.poll(&pfd, 1, 5000) == 1);
    try T.expect(child.pump());
    try T.expectEqual(@as(u32, 150), child.metrics().width);
    try T.expectEqual(@as(usize, 1), seen.metrics_calls);

    const ev = x11.exposeEvent(child.window, 0, 0, 1, 1, 0);
    try rig.poke.sendEvent(child.window, false, 0, &ev);
    try rig.poke.sync();
    try T.expect(linux.poll(&pfd, 1, 5000) == 1);
    try T.expect(child.pump());
    try T.expectEqual(@as(usize, 1), seen.damage_calls);

    try rig.setResources("Xft.dpi: 288\n");
    try T.expect(linux.poll(&pfd, 1, 5000) == 1);
    try T.expect(child.pump());
    try T.expectEqual(@as(f32, 3.0), child.metrics().scale);

    // The window's parent going away destroys it, and the child says so.
    try rig.poke.destroyWindow(parent);
    try rig.poke.sync();
    try T.expect(linux.poll(&pfd, 1, 5000) == 1);
    try T.expect(!child.pump());
}

test "a foreign child's pump is false once its connection is lost" {
    const rig = try Rig.start(.{});
    defer rig.stop();
    const parent = try rig.poke.allocId();
    try rig.poke.createWindow(.{ .id = parent, .parent = rig.poke.setup.root, .width = 20, .height = 20 });
    try rig.poke.sync();
    const child = try ChildWindow.create(T.allocator, .{ .x11 = .{ .display = rig.srv.display(), .window = parent } }, .{});
    defer child.destroy();
    rig.srv.crash();
    var pfd = [_]linux.pollfd{.{ .fd = child.fd(), .events = linux.POLL.IN }};
    try T.expect(linux.poll(&pfd, 1, 5000) == 1);
    try T.expect(!child.pump());
    try T.expect(!child.pump());
}

test "a host's child is pumped by the host: its own pump does nothing" {
    const rig = try Rig.start(.{});
    defer rig.stop();
    const host = try HostWindow.create(T.allocator, "t", 100, 100, false, .auto);
    defer host.destroy();
    const child = try ChildWindow.create(T.allocator, .{ .host = host }, .{});
    defer child.destroy();
    try T.expect(child.pump());
    try T.expect(!child.closed);
    // Its window destroyed behind its back: the host forwards the event and the child knows.
    try rig.poke.destroyWindow(child.window);
    try rig.poke.sync();
    host.wait(2000);
    try T.expect(host.pump());
    try T.expect(child.closed);
}

test "creation failures: no display, a missing server, a bad parent, an unbuilt backend" {
    xt.clearDisplay();
    try T.expectError(error.NoDisplay, HostWindow.create(T.allocator, "t", 10, 10, false, .auto));
    try T.expectError(error.NoDisplay, HostWindow.create(T.allocator, "t", 10, 10, false, .wayland));
    try T.expectError(error.NoDisplay, ChildWindow.create(T.allocator, .{ .x11 = .{ .window = 1 } }, .{}));
    xt.setEnv("DISPLAY", ":65001");
    defer xt.clearDisplay();
    try T.expectError(error.ConnectFailed, HostWindow.create(T.allocator, "t", 10, 10, false, .auto));

    const rig = try Rig.start(.{});
    defer rig.stop();
    try T.expectError(error.CreateWindowFailed, ChildWindow.create(T.allocator, .{ .x11 = .{ .display = rig.srv.display(), .window = 0x7777777 } }, .{}));
    const host = try HostWindow.create(T.allocator, "t", 10, 10, false, .auto);
    defer host.destroy();
}

test "a server that wants a cookie the host does not have is AuthFailed" {
    var tmp = T.tmpDir(.{});
    defer tmp.cleanup();
    var path_buf: [128]u8 = undefined;
    const path = try std.fmt.bufPrint(&path_buf, ".zig-cache/tmp/{s}/server", .{tmp.sub_path});
    const res = try std.process.run(T.allocator, T.io, .{ .argv = &.{ "xauth", "-q", "-f", path, "add", ":0", ".", "00112233445566778899aabbccddeeff" } });
    defer T.allocator.free(res.stdout);
    defer T.allocator.free(res.stderr);
    var srv = try xt.Server.start(.{ .auth_file = path });
    defer srv.stop();
    xt.useDisplay(&srv);
    defer xt.clearDisplay();
    const saved = if (std.c.getenv("XAUTHORITY")) |p| try T.allocator.dupeSentinel(u8, std.mem.span(p), 0) else null;
    defer if (saved) |p| T.allocator.free(p);
    defer xt.restoreEnv("XAUTHORITY", saved);
    xt.setEnv("XAUTHORITY", no_auth);
    try T.expectError(error.AuthFailed, HostWindow.create(T.allocator, "t", 10, 10, false, .auto));
    try T.expectError(error.AuthFailed, ChildWindow.create(T.allocator, .{ .x11 = .{ .window = 1 } }, .{}));
}

test "a host whose server dies reports closed from pump, and wait does not hang" {
    const rig = try Rig.start(.{});
    defer rig.stop();
    const host = try HostWindow.create(T.allocator, "t", 100, 100, false, .auto);
    defer host.destroy();
    const child = try ChildWindow.create(T.allocator, .{ .host = host }, .{});
    defer child.destroy();
    host.attach(child);
    try T.expect(host.pump());
    rig.srv.crash();
    host.wait(10_000);
    try T.expect(!host.pump());
    host.setTitle("after the crash");
    host.resizeClient(10, 10);
    child.setBounds(0, 0, 5, 5);
    try T.expect(!host.pump());
}

test "a failed resize round trip closes the host" {
    const rig = try Rig.start(.{});
    defer rig.stop();
    const host = try HostWindow.create(T.allocator, "t", 100, 100, false, .auto);
    defer host.destroy();
    rig.srv.crash();
    host.resizeClient(10, 10);
    try T.expect(host.closed);
}

/// Runs `f` once per allocation it makes, failing that one: each run must succeed or be `OutOfMemory`, and the testing allocator
/// under it finds what leaked. (`std.testing.checkAllAllocationFailures` wants the same allocation count every run; the reads
/// of a live server do not give it.)
fn failEachAllocation(comptime f: anytype, args: anytype) !void {
    var index: usize = 0;
    while (true) : (index += 1) {
        var failing = T.FailingAllocator.init(T.allocator, .{ .fail_index = index });
        @call(.auto, f, .{failing.allocator()} ++ args) catch |e| try T.expectEqual(error.OutOfMemory, e);
        if (!failing.has_induced_failure) return;
    }
}

fn createAll(a: std.mem.Allocator) !void {
    const host = try HostWindow.create(a, "title", 64, 48, false, .auto);
    defer host.destroy();
    const child = try ChildWindow.create(a, .{ .host = host }, .{});
    defer child.destroy();
}

test "every allocation failure in creating a host and child is OutOfMemory and frees everything" {
    const rig = try Rig.start(.{});
    defer rig.stop();
    try failEachAllocation(createAll, .{});
}

fn createForeign(a: std.mem.Allocator, display: []const u8, parent: u32) !void {
    const child = try ChildWindow.create(a, .{ .x11 = .{ .display = display, .window = parent } }, .{});
    defer child.destroy();
}

test "every allocation failure in creating a foreign child is OutOfMemory and frees everything" {
    const rig = try Rig.start(.{});
    defer rig.stop();
    const parent = try rig.poke.allocId();
    try rig.poke.createWindow(.{ .id = parent, .parent = rig.poke.setup.root, .width = 20, .height = 20 });
    try rig.poke.sync();
    try failEachAllocation(createForeign, .{ rig.srv.display(), parent });
}

test "a window destroyed by someone else closes the host" {
    const rig = try Rig.start(.{});
    defer rig.stop();
    const host = try HostWindow.create(T.allocator, "t", 100, 100, false, .auto);
    defer host.destroy();
    try rig.poke.destroyWindow(host.window);
    try rig.poke.sync();
    host.wait(5000);
    try T.expect(!host.pump());
}

test "a connection that can no longer send closes the host and a foreign child at pump" {
    const rig = try Rig.start(.{});
    defer rig.stop();
    const host = try HostWindow.create(T.allocator, "t", 100, 100, false, .auto);
    defer host.destroy();
    try host.conn.configureWindow(host.window, .{ .width = 5 });
    _ = linux.shutdown(host.conn.fd, 1);
    try T.expect(!host.pump());

    const parent = try rig.poke.allocId();
    try rig.poke.createWindow(.{ .id = parent, .parent = rig.poke.setup.root, .width = 20, .height = 20 });
    try rig.poke.sync();
    const child = try ChildWindow.create(T.allocator, .{ .x11 = .{ .display = rig.srv.display(), .window = parent } }, .{});
    defer child.destroy();
    try child.conn.configureWindow(child.window, .{ .width = 5 });
    _ = linux.shutdown(child.conn.fd, 1);
    try T.expect(!child.pump());
}

var fake_wheel: win.wheel.Wheel = .{};

fn fakeWheelSource(_: std.mem.Allocator) win.wheel.Wheel {
    return fake_wheel;
}

test "wheel settings: read at creation, re-read by refreshSystem, an event and hook call only when they change, kept through a resize" {
    const rig = try Rig.start(.{});
    defer rig.stop();
    const host = try HostWindow.create(T.allocator, "t", 100, 100, false, .auto);
    defer host.destroy();
    fake_wheel = .{ .lines = 7, .chars = 3 };
    const child = try ChildWindow.create(T.allocator, .{ .host = host }, .{ .width = 100, .height = 100, .wheel_source = fakeWheelSource });
    defer child.destroy();
    var seen: Seen = .{};
    child.setMetricsHook(Seen.onMetrics, &seen);
    try T.expectEqual(@as(u32, 7), child.metrics().lines_per_notch);
    try T.expectEqual(@as(u32, 3), child.metrics().chars_per_notch);

    child.refreshSystem();
    try T.expectEqual(@as(usize, 0), seen.metrics_calls);

    fake_wheel = .{ .lines = 1, .chars = 5 };
    child.refreshSystem();
    try T.expectEqual(@as(usize, 1), seen.metrics_calls);
    try T.expectEqual(@as(u32, 1), seen.last.lines_per_notch);
    try T.expectEqual(@as(u32, 5), seen.last.chars_per_notch);
    try T.expectEqual(@as(u32, 100), seen.last.width);
    var evs: [4]input.InputEvent = undefined;
    try T.expectEqual(@as(usize, 1), drain(child, &evs));
    try T.expectEqual(@as(u32, 1), evs[0].metrics.lines_per_notch);

    host.resizeClient(120, 90);
    try T.expectEqual(@as(u32, 1), child.metrics().lines_per_notch);
    try T.expectEqual(@as(u32, 120), child.metrics().width);
}

test "with no config the default wheel source gives 3 and 3" {
    const rig = try Rig.start(.{});
    defer rig.stop();
    const host = try HostWindow.create(T.allocator, "t", 100, 100, false, .auto);
    defer host.destroy();
    const none = struct {
        fn f(a: std.mem.Allocator) win.wheel.Wheel {
            return win.wheel.readDirs(a, &.{"/nonexistent/dir"});
        }
    };
    const child = try ChildWindow.create(T.allocator, .{ .host = host }, .{ .width = 100, .height = 100, .wheel_source = none.f });
    defer child.destroy();
    try T.expectEqual(@as(u32, 3), child.metrics().lines_per_notch);
    try T.expectEqual(@as(u32, 3), child.metrics().chars_per_notch);
}
