//! Tests of the IME on the Linux windows: a window on an Xvfb of the test's own, keys injected with XTEST, and a fake fcitx5 or ibus
//! (`testing.ime`) on a private socket, which the environment names (nothing here reaches a real session bus or daemon).
const std = @import("std");
const input = @import("wgz_input");
const win = @import("window.zig");
const ime = @import("ime.zig");
const ime_tests = @import("ime_tests.zig");
const testing = @import("testing.zig");
const fake = testing.ime;
const dbus = @import("dbus.zig");
const T = std.testing;

const caret: input.Rect = .{ .x = 10, .y = 20, .width = 2, .height = 18 };

/// A server, a host and a keyboard child focused on it, and a fake daemon (or none) that the environment names.
const F = struct {
    env: fake.Env,
    fake: ?*fake.Fake,
    rig: *testing.Rig,
    host: *win.HostWindow,
    child: *win.ChildWindow,
    child_gone: bool = false,
    /// Everything the child has delivered.
    evs: std.ArrayList(input.InputEvent) = .empty,

    const Options = struct { flavor: ?ime.Flavor = null, keyboard: bool = true, preedit: bool = false, reset_commits: bool = false };

    fn start(o: Options) !F {
        var env = try fake.Env.isolate(T.allocator);
        errdefer env.restore();
        const daemon: ?*fake.Fake = if (o.flavor) |fl| try fake.Fake.start(T.allocator, .{ .flavor = fl, .reset_commits = o.reset_commits }) else null;
        errdefer if (daemon) |d| d.stop();
        if (daemon) |d| env.use(d);
        const rig = try testing.Rig.start(.{});
        errdefer rig.stop();
        const host = try win.HostWindow.create(T.allocator, "ime", 200, 100, true, .x11);
        errdefer host.destroy();
        const child = try win.ChildWindow.create(T.allocator, .{ .host = host }, .{ .width = 200, .height = 100, .keyboard = o.keyboard, .preedit = o.preedit });
        errdefer child.destroy();
        host.attach(child);
        var f: F = .{ .env = env, .fake = daemon, .rig = rig, .host = host, .child = child };
        f.settle();
        f.drain();
        if (o.keyboard) {
            try rig.setFocus(child.window);
            f.settle();
            try T.expect(f.child.has_focus);
            f.drain();
        }
        return f;
    }

    fn stop(self: *F) void {
        if (!self.child_gone) self.child.destroy();
        self.host.destroy();
        self.rig.stop();
        if (self.fake) |d| d.stop();
        self.evs.deinit(T.allocator);
        self.env.restore();
    }

    fn settle(self: *F) void {
        for (0..3) |_| {
            self.host.conn.sync() catch {};
            _ = self.host.pump();
        }
    }

    fn drain(self: *F) void {
        while (self.child.input.pop()) |_| {}
        self.evs.clearRetainingCapacity();
    }

    /// Pumps the window and collects what it delivered.
    fn poll(self: *F) void {
        _ = self.host.pump();
        while (self.child.input.pop()) |ev| self.evs.append(T.allocator, ev) catch {};
    }

    /// Pumps until `cond` holds of the collected events (3 s at most).
    fn until(self: *F, comptime cond: fn (*F) bool) !void {
        const end = dbus.nowMs() + 3000;
        while (true) {
            self.poll();
            if (cond(self)) return;
            if (dbus.nowMs() > end) return error.Timeout;
            self.host.wait(5);
        }
    }

    fn count(self: *const F, comptime tag: std.meta.Tag(input.InputEvent)) usize {
        var n: usize = 0;
        for (self.evs.items) |e| n += @intFromBool(e == tag);
        return n;
    }

    /// The `text` codepoints collected so far.
    fn texts(self: *const F, buf: []u21) []const u21 {
        var n: usize = 0;
        for (self.evs.items) |e| if (e == .text) {
            buf[n] = e.text;
            n += 1;
        };
        return buf[0..n];
    }

    fn press(self: *F, key: input.Key, down: bool) !void {
        try self.rig.fakeKeyOf(key, down);
        self.host.conn.sync() catch {};
    }

    /// A press and release of `key`, handled by the window as far as the daemon allows.
    fn tap(self: *F, key: input.Key) !void {
        try self.press(key, true);
        try self.press(key, false);
        self.poll();
    }

    /// Waits (3 s at most) until the fake has `n` records of kind `tag`, pumping the window.
    fn waitRecords(self: *F, comptime tag: std.meta.Tag(fake.Record), n: usize) !void {
        const end = dbus.nowMs() + 3000;
        while (self.fake.?.count(tag) < n) {
            if (dbus.nowMs() > end) return error.Timeout;
            self.poll();
            self.host.wait(5);
        }
    }

    /// Pumps for `ms` milliseconds, collecting what the window delivers: long enough for anything the daemon sends to arrive.
    fn pumpFor(self: *F, ms: u64) void {
        const end = dbus.nowMs() + ms;
        while (dbus.nowMs() < end) {
            self.poll();
            self.host.wait(5);
        }
        self.poll();
    }

    /// Where the first record of kind `tag` is in the fake's log.
    fn recordIndex(self: *F, comptime tag: std.meta.Tag(fake.Record)) !usize {
        const rs = try self.fake.?.records(T.allocator);
        defer T.allocator.free(rs);
        for (rs, 0..) |r, i| if (r == tag) return i;
        return error.NoRecord;
    }

    /// Text input on with the daemon told, and a composition of `text` showing.
    fn composing(self: *F, text: []const u8) !void {
        self.child.setTextInput(true, caret);
        try self.waitRecords(.focus_in, 1);
        try self.fake.?.emitPreedit(text, @intCast(text.len));
        try self.until(struct {
            fn c(x: *F) bool {
                return x.count(.preedit) >= 1;
            }
        }.c);
        self.evs.clearRetainingCapacity();
    }

    fn waitText(self: *F, n: usize) !void {
        const end = dbus.nowMs() + 3000;
        while (self.count(.text) < n) {
            if (dbus.nowMs() > end) return error.Timeout;
            self.poll();
            self.host.wait(5);
        }
    }
};

const flavors = [_]ime.Flavor{ .fcitx, .ibus };

test "window ime: a handled key types nothing itself and the daemon's commit arrives as text, CJK and beyond the BMP" {
    for (flavors) |flavor| {
        var f = try F.start(.{ .flavor = flavor });
        defer f.stop();
        try f.fake.?.answer(&.{.{ .handled = true, .commit = "日本語\u{20BB7}" }});
        f.child.setTextInput(true, caret);
        try f.tap(.a);
        try f.waitText(4);
        var buf: [16]u21 = undefined;
        try T.expectEqualSlices(u21, &.{ 0x65E5, 0x672C, 0x8A9E, 0x20BB7 }, f.texts(&buf));
        // The key events came first, in order, and no 'a'.
        try T.expect(f.evs.items[0] == .key and f.evs.items[0].key.phase == .down and f.evs.items[0].key.key == .a);
        try T.expect(f.evs.items[1] == .key and f.evs.items[1].key.phase == .up);
        try T.expectEqual(@as(usize, 2), f.count(.key));
    }
}

test "window ime: an unhandled key types through the keymap, Shift and all" {
    for (flavors) |flavor| {
        var f = try F.start(.{ .flavor = flavor });
        defer f.stop();
        f.child.setTextInput(true, caret);
        try f.tap(.a);
        try f.press(.shift_left, true);
        try f.tap(.a);
        try f.press(.shift_left, false);
        try f.waitText(2);
        var buf: [16]u21 = undefined;
        try T.expectEqualSlices(u21, &.{ 'a', 'A' }, f.texts(&buf));
        // What the daemon was offered: the key as the keymap names it, the X state, and the releases too.
        try f.waitRecords(.key, 6);
        const keys = try f.fake.?.keys(T.allocator);
        defer T.allocator.free(keys);
        try T.expectEqual(@as(usize, 6), keys.len); // a down, a up, shift down, a down, a up, shift up
        try T.expectEqual(@as(u32, 'a'), keys[0].keyval);
        try T.expectEqual(@as(u32, 'A'), keys[3].keyval);
        try T.expectEqual(@as(u32, 1), keys[3].state & 1); // Shift
        try T.expect(keys[1].release and !keys[0].release);
        const evdev_a: u32 = 30;
        try T.expectEqual(if (flavor == .fcitx) evdev_a + 8 else evdev_a, keys[0].keycode);
    }
}

test "window ime: text order equals key order when the daemon's answers are delayed" {
    for (flavors) |flavor| {
        var f = try F.start(.{ .flavor = flavor });
        defer f.stop();
        try f.fake.?.answer(&.{ .{ .delay_ms = 150 }, .{ .handled = true, .commit = "漢" }, .{} });
        f.child.setTextInput(true, caret);
        try f.press(.a, true);
        try f.press(.a, false);
        try f.press(.b, true);
        try f.press(.b, false);
        try f.press(.c, true);
        try f.press(.c, false);
        f.poll();
        var buf: [16]u21 = undefined;
        try T.expectEqual(@as(usize, 0), f.texts(&buf).len); // the first answer is still on its way
        try f.waitText(3);
        try T.expectEqualSlices(u21, &.{ 'a', 0x6F22, 'c' }, f.texts(&buf));
        try T.expectEqual(@as(usize, 6), f.count(.key)); // the keys themselves were never held back
    }
}

test "window ime: the caret reaches the daemon in root coordinates, and again when it or the window moves" {
    for (flavors) |flavor| {
        var f = try F.start(.{ .flavor = flavor });
        defer f.stop();
        try f.host.conn.configureWindow(f.host.window, .{ .x = 100, .y = 50 });
        f.settle();
        f.child.setTextInput(true, caret);
        try f.waitRecords(.cursor, 1);
        try T.expectEqual([4]i32{ 110, 70, 2, 18 }, f.fake.?.last(.cursor).?);
        f.child.setTextInput(true, .{ .x = 40, .y = 5, .width = 3, .height = 20 });
        try f.waitRecords(.cursor, 2);
        try T.expectEqual([4]i32{ 140, 55, 3, 20 }, f.fake.?.last(.cursor).?);
        try f.host.conn.configureWindow(f.host.window, .{ .x = 300, .y = 200 });
        try f.waitRecords(.cursor, 3);
        try T.expectEqual([4]i32{ 340, 205, 3, 20 }, f.fake.?.last(.cursor).?);
    }
}

test "window ime: setTextInput(false) and focus loss send focus-out, and the focus back sends focus-in again" {
    for (flavors) |flavor| {
        var f = try F.start(.{ .flavor = flavor });
        defer f.stop();
        f.child.setTextInput(true, caret);
        try f.waitRecords(.focus_in, 1);
        f.child.setTextInput(false, caret);
        try f.waitRecords(.focus_out, 1);
        f.child.setTextInput(true, caret);
        try f.waitRecords(.focus_in, 2);
        try f.rig.setFocus(f.rig.poke.setup.root);
        try f.waitRecords(.focus_out, 2);
        try f.rig.setFocus(f.child.window);
        try f.waitRecords(.focus_in, 3);
        try T.expectEqual(@as(usize, 1), f.fake.?.count(.create));
    }
}

test "window ime: with text input off, or without keyboard, the daemon is never involved" {
    {
        var f = try F.start(.{ .flavor = .fcitx });
        defer f.stop();
        try f.tap(.a);
        f.poll();
        try T.expectEqual(@as(usize, 0), f.fake.?.count(.create));
        try T.expectEqual(@as(usize, 0), f.fake.?.count(.key));
        try T.expectEqual(@as(usize, 0), f.count(.text));
    }
    {
        var f = try F.start(.{ .flavor = .ibus, .keyboard = false });
        defer f.stop();
        f.child.setTextInput(true, caret);
        f.settle();
        try T.expectEqual(@as(usize, 0), f.fake.?.count(.create));
    }
}

test "window ime: a daemon that hangs is dropped after the timeout, and typing continues through the keymap" {
    var f = try F.start(.{ .flavor = .fcitx });
    defer f.stop();
    f.fake.?.setDefault(.{ .hang = true });
    f.child.setTextInput(true, caret);
    const t0 = dbus.nowMs();
    try f.tap(.a);
    try f.tap(.b);
    try f.waitText(2);
    try T.expect(dbus.nowMs() - t0 >= ime.timeout_ms - 100);
    var buf: [16]u21 = undefined;
    try T.expectEqualSlices(u21, &.{ 'a', 'b' }, f.texts(&buf));
    // From now on a key types at once.
    f.evs.clearRetainingCapacity();
    try f.tap(.c);
    f.poll();
    try T.expectEqualSlices(u21, &.{'c'}, f.texts(&buf));
}

test "window ime: a child of a foreign window learns the deadline of a hung daemon, and pump types the key once it has passed" {
    var env = try fake.Env.isolate(T.allocator);
    defer env.restore();
    const daemon = try fake.Fake.start(T.allocator, .{ .flavor = .fcitx });
    defer daemon.stop();
    env.use(daemon);
    const rig = try testing.Rig.start(.{});
    defer rig.stop();
    const parent = try rig.poke.allocId();
    try rig.poke.createWindow(.{ .id = parent, .parent = rig.poke.setup.root, .width = 200, .height = 100 });
    try rig.poke.mapWindow(parent);
    try rig.poke.sync();
    const child = try win.ChildWindow.create(T.allocator, .{ .x11 = .{ .display = rig.srv.display(), .window = parent } }, .{ .width = 200, .height = 100, .keyboard = true });
    defer child.destroy();
    try rig.setFocus(child.window);
    try T.expectEqual(@as(?u32, null), child.imeTimeoutMs());
    child.setTextInput(true, caret);
    var pfd = [_]std.os.linux.pollfd{.{ .fd = child.fd(), .events = std.os.linux.POLL.IN }};
    var tries: usize = 0;
    while (!child.has_focus or child.imeFd() < 0) : (tries += 1) {
        if (tries > 200) return error.Timeout;
        _ = std.os.linux.poll(&pfd, 1, 10);
        try T.expect(child.pump());
    }
    while (child.input.pop()) |_| {}
    daemon.setDefault(.{ .hang = true });
    try rig.fakeKeyOf(.a, true);
    try rig.fakeKeyOf(.a, false);
    // The key waits for the daemon, and the host is told how long it may block.
    var due: ?u32 = null;
    tries = 0;
    while (due == null) : (tries += 1) {
        if (tries > 200) return error.Timeout;
        _ = std.os.linux.poll(&pfd, 1, 10);
        try T.expect(child.pump());
        due = child.imeTimeoutMs();
    }
    try T.expect(due.? <= ime.timeout_ms);
    // A host that polls both sockets for that long and pumps gets the text, with no X event to wake it.
    const end = dbus.nowMs() + due.? + 3000;
    var got = false;
    while (!got and dbus.nowMs() < end) {
        var fds = [_]std.os.linux.pollfd{
            .{ .fd = child.fd(), .events = std.os.linux.POLL.IN },
            .{ .fd = child.imeFd(), .events = std.os.linux.POLL.IN },
        };
        const wait: u32 = child.imeTimeoutMs() orelse 3000;
        _ = std.os.linux.poll(&fds, 2, @intCast(wait));
        try T.expect(child.pump());
        while (child.input.pop()) |ev| if (ev == .text and ev.text == 'a') {
            got = true;
        };
    }
    try T.expect(got);
    try T.expectEqual(@as(?u32, null), child.imeTimeoutMs());
}

test "window ime: with no daemon the keymap path types, as without IME support" {
    var f = try F.start(.{});
    defer f.stop();
    f.child.setTextInput(true, caret);
    try f.tap(.a);
    f.settle();
    f.poll();
    var buf: [16]u21 = undefined;
    try T.expectEqualSlices(u21, &.{'a'}, f.texts(&buf));
}

test "window ime: with ChildOptions.preedit the composition arrives as preedit events, cleared before a commit and on focus loss" {
    for (flavors) |flavor| {
        var f = try F.start(.{ .flavor = flavor, .preedit = true });
        defer f.stop();
        try f.fake.?.answer(&.{.{ .handled = true, .preedit = "にほん" }});
        f.child.setTextInput(true, caret);
        try f.tap(.a);
        try f.until(struct {
            fn c(x: *F) bool {
                return x.count(.preedit) >= 1;
            }
        }.c);
        var p: input.Preedit = undefined;
        for (f.evs.items) |e| if (e == .preedit) {
            p = e.preedit;
        };
        try T.expectEqualStrings("にほん", p.text());
        try T.expectEqual(input.PreeditRange{ .start = 9, .end = 9 }, p.cursor.?);

        f.evs.clearRetainingCapacity();
        try f.fake.?.emitCommit("日本");
        try f.waitText(2);
        try T.expect(f.evs.items[0] == .preedit and f.evs.items[0].preedit.isEmpty());
        try T.expect(f.evs.items[1] == .text and f.evs.items[2] == .text);

        // Another composition, and the focus goes: it is cleared.
        try f.fake.?.emitPreedit("x", 1);
        try f.until(struct {
            fn c(x: *F) bool {
                return x.count(.preedit) >= 2;
            }
        }.c);
        f.evs.clearRetainingCapacity();
        try f.rig.setFocus(f.rig.poke.setup.root);
        try f.until(struct {
            fn c(x: *F) bool {
                return x.count(.focus) >= 1;
            }
        }.c);
        // Cleared before the focus event, as on Win32: nothing is composing once focus is gone.
        var cleared = false;
        for (f.evs.items) |e| {
            if (e == .preedit and e.preedit.isEmpty()) cleared = true;
            if (e == .focus) try T.expect(cleared);
        }
        try T.expect(cleared);
    }
}

test "window ime: without the preedit option the daemon draws the composition and none is reported" {
    var f = try F.start(.{ .flavor = .fcitx });
    defer f.stop();
    try f.fake.?.answer(&.{.{ .handled = true, .preedit = "にほん" }});
    f.child.setTextInput(true, caret);
    try f.tap(.a);
    try f.fake.?.emitCommit("日");
    try f.waitText(1);
    try T.expectEqual(@as(usize, 0), f.count(.preedit));
    try T.expectEqual(@as(u64, 0), f.fake.?.last(.caps).?); // no preedit capability declared
}

test "window ime: setTextInput from another thread wakes the window thread, which tells the daemon at once" {
    var f = try F.start(.{ .flavor = .ibus });
    defer f.stop();
    const Setter = struct {
        fn run(c: *win.ChildWindow) void {
            ime_tests.sleepMs(50);
            c.setTextInput(true, caret);
        }
    };
    const t = try std.Thread.spawn(.{}, Setter.run, .{f.child});
    const t0 = dbus.nowMs();
    f.host.wait(10_000); // ended by the wake, not by the timeout
    const waited = dbus.nowMs() - t0;
    t.join();
    f.poll();
    try T.expect(waited < 5000);
    try f.waitRecords(.focus_in, 1);
}

test "window ime: destroying the window tells the daemon the context is done" {
    var f = try F.start(.{ .flavor = .fcitx });
    defer f.stop();
    f.child.setTextInput(true, caret);
    try f.waitRecords(.focus_in, 1);
    f.child.destroy();
    f.child_gone = true;
    const end = dbus.nowMs() + 3000;
    while (f.fake.?.count(.destroy) == 0 and dbus.nowMs() < end) ime_tests.sleepMs(2);
    try T.expectEqual(@as(usize, 1), f.fake.?.count(.destroy));
    try T.expectEqual(@as(usize, 1), f.fake.?.count(.focus_out));
}

// ---------------------------------------------------------------- cancelling the composition

test "window ime: cancelComposition mid-composition sends one reset and no focus-out, and gives one empty preedit and no text" {
    for (flavors) |flavor| for ([_]bool{ false, true }) |reset_commits| {
        var f = try F.start(.{ .flavor = flavor, .preedit = true, .reset_commits = reset_commits });
        defer f.stop();
        try f.composing("한");
        f.child.cancelComposition();
        try f.waitRecords(.reset, 1);
        f.pumpFor(150); // a commit the daemon makes of the composition it reset arrives, and is dropped
        try T.expectEqual(@as(usize, 1), f.evs.items.len);
        try T.expect(f.evs.items[0] == .preedit and f.evs.items[0].preedit.isEmpty());
        try T.expectEqual(@as(usize, 1), f.fake.?.count(.reset));
        try T.expectEqual(@as(usize, 0), f.fake.?.count(.focus_out));
        // Text input stays on and the daemon focused: the next composition is delivered.
        try f.fake.?.emitPreedit("に", 3);
        try f.until(struct {
            fn c(x: *F) bool {
                return x.count(.preedit) >= 2;
            }
        }.c);
        try T.expectEqualStrings("に", f.evs.items[1].preedit.text());
    };
}

test "window ime: a key pressed right after a cancel is offered, and its commit is text even inside the discard window" {
    for (flavors) |flavor| {
        var f = try F.start(.{ .flavor = flavor, .preedit = true, .reset_commits = true });
        defer f.stop();
        try f.composing("に");
        f.child.cancelComposition();
        try f.waitRecords(.reset, 1);
        try T.expect(f.child.ime.discarding());
        try f.fake.?.answer(&.{.{ .handled = true, .commit = "あ" }});
        try f.tap(.a);
        try f.waitText(1);
        var buf: [4]u21 = undefined;
        try T.expectEqualSlices(u21, &.{0x3042}, f.texts(&buf));
    }
}

test "window ime: a cancel with no composition and no unanswered key sends reset, delivers nothing, and drops no later commit" {
    for (flavors) |flavor| {
        var f = try F.start(.{ .flavor = flavor, .preedit = true });
        defer f.stop();
        f.child.setTextInput(true, caret);
        try f.waitRecords(.focus_in, 1);
        f.drain();
        f.child.cancelComposition();
        try f.waitRecords(.reset, 1);
        f.poll();
        try T.expectEqual(@as(usize, 0), f.evs.items.len);
        try T.expect(!f.child.ime.discarding());
        try f.fake.?.emitCommit("日");
        try f.waitText(1);
    }
}

test "window ime: setTextInput(false) mid-composition resets before focus-out, and gives one empty preedit and no text" {
    for (flavors) |flavor| for ([_]bool{ false, true }) |reset_commits| {
        var f = try F.start(.{ .flavor = flavor, .preedit = true, .reset_commits = reset_commits });
        defer f.stop();
        try f.composing("한");
        f.child.setTextInput(false, caret);
        try f.waitRecords(.focus_out, 1);
        f.pumpFor(150);
        try T.expect(try f.recordIndex(.reset) < try f.recordIndex(.focus_out));
        try T.expectEqual(@as(usize, 1), f.evs.items.len);
        try T.expect(f.evs.items[0] == .preedit and f.evs.items[0].preedit.isEmpty());
    };
}

test "window ime: focus loss mid-composition on a preedit window commits the last preedit, resets, then releases keys and loses focus" {
    for (flavors) |flavor| for ([_]bool{ false, true }) |reset_commits| {
        var f = try F.start(.{ .flavor = flavor, .preedit = true, .reset_commits = reset_commits });
        defer f.stop();
        f.child.setTextInput(true, caret);
        try f.waitRecords(.focus_in, 1);
        try f.press(.shift_left, true); // held when the focus goes
        try f.waitRecords(.key, 1);
        try f.composing("한");
        try f.rig.setFocus(f.rig.poke.setup.root);
        try f.until(struct {
            fn c(x: *F) bool {
                return x.count(.focus) >= 1;
            }
        }.c);
        // The daemon's own commit of what it reset arrives, and is not typed a second time. Here the window has no focus, which
        // alone drops it; the test of focus out and back in before a pump is the one where only the discard window does.
        f.pumpFor(150);
        try T.expectEqual(@as(usize, 4), f.evs.items.len);
        try T.expect(f.evs.items[0] == .preedit and f.evs.items[0].preedit.isEmpty());
        try T.expect(f.evs.items[1] == .text and f.evs.items[1].text == 0xD55C);
        try T.expect(f.evs.items[2] == .key and f.evs.items[2].key.phase == .up and f.evs.items[2].key.key == .shift_left);
        try T.expect(f.evs.items[3] == .focus and !f.evs.items[3].focus);
        try T.expect(try f.recordIndex(.reset) < try f.recordIndex(.focus_out));
    };
}

test "window ime: focus out and back in before a pump types the composition once, though the daemon commits what it resets" {
    for (flavors) |flavor| {
        var f = try F.start(.{ .flavor = flavor, .preedit = true, .reset_commits = true });
        defer f.stop();
        try f.composing("한");
        // Both focus events reach the window in one pump, so it is focused again before the daemon's commit is read.
        try f.rig.setFocus(f.rig.poke.setup.root);
        try f.rig.setFocus(f.child.window);
        f.pumpFor(200);
        var buf: [8]u21 = undefined;
        try T.expectEqualSlices(u21, &.{0xD55C}, f.texts(&buf));
        try T.expectEqual(@as(usize, 1), f.fake.?.count(.reset));
    }
}

test "window ime: on a preedit window a commit sent before the focus left is text, ahead of the focus event" {
    for (flavors) |flavor| {
        var f = try F.start(.{ .flavor = flavor, .preedit = true });
        defer f.stop();
        f.child.setTextInput(true, caret);
        try f.waitRecords(.focus_in, 1);
        f.drain();
        try f.fake.?.emitCommit("日");
        // The commit waits on the socket, unread, when the focus goes.
        var pfd = [_]std.os.linux.pollfd{.{ .fd = f.child.imeFd(), .events = std.os.linux.POLL.IN }};
        _ = std.os.linux.poll(&pfd, 1, 3000);
        try T.expect(pfd[0].revents & std.os.linux.POLL.IN != 0);
        try f.rig.setFocus(f.rig.poke.setup.root);
        try f.until(struct {
            fn c(x: *F) bool {
                return x.count(.focus) >= 1;
            }
        }.c);
        f.pumpFor(50);
        var buf: [4]u21 = undefined;
        try T.expectEqualSlices(u21, &.{0x65E5}, f.texts(&buf));
        var text_at: ?usize = null;
        var focus_at: ?usize = null;
        for (f.evs.items, 0..) |e, i| {
            if (e == .text) text_at = i;
            if (e == .focus and !e.focus) focus_at = i;
        }
        try T.expect(text_at.? < focus_at.?);
    }
}

test "window ime: focus loss with no composition showing sends no reset and types nothing" {
    for (flavors) |flavor| {
        var f = try F.start(.{ .flavor = flavor, .preedit = true, .reset_commits = true });
        defer f.stop();
        f.child.setTextInput(true, caret);
        try f.waitRecords(.focus_in, 1);
        try f.rig.setFocus(f.rig.poke.setup.root);
        try f.waitRecords(.focus_out, 1);
        f.pumpFor(50);
        try T.expectEqual(@as(usize, 0), f.fake.?.count(.reset));
        try T.expectEqual(@as(usize, 0), f.count(.text));
        try T.expectEqual(@as(usize, 0), f.count(.preedit));
    }
}

test "window ime: focus loss on a window without the preedit option sends no reset, and the daemon's own commit is text" {
    for (flavors) |flavor| {
        var f = try F.start(.{ .flavor = flavor, .reset_commits = true });
        defer f.stop();
        f.child.setTextInput(true, caret);
        try f.waitRecords(.focus_in, 1);
        try f.fake.?.emitPreedit("한", 3); // the daemon draws it; the window delivers none
        f.pumpFor(20);
        try f.rig.setFocus(f.rig.poke.setup.root);
        try f.waitText(1);
        try T.expectEqual(@as(usize, 0), f.fake.?.count(.reset));
        var buf: [4]u21 = undefined;
        try T.expectEqualSlices(u21, &.{0xD55C}, f.texts(&buf));
    }
}

test "window ime: cancelComposition from another thread ends the wait and applies at the next pump" {
    var f = try F.start(.{ .flavor = .ibus, .preedit = true });
    defer f.stop();
    f.child.setTextInput(true, caret);
    try f.waitRecords(.focus_in, 1);
    const Canceller = struct {
        fn run(c: *win.ChildWindow) void {
            ime_tests.sleepMs(50);
            c.cancelComposition();
        }
    };
    const t = try std.Thread.spawn(.{}, Canceller.run, .{f.child});
    const t0 = dbus.nowMs();
    f.host.wait(10_000); // ended by the wake, not by the timeout
    const waited = dbus.nowMs() - t0;
    t.join();
    try T.expect(waited < 5000);
    try f.waitRecords(.reset, 1);
}

test "window ime: text input off and on again before a pump sends neither reset nor focus-out, but a cancel between them resets" {
    for (flavors) |flavor| {
        var f = try F.start(.{ .flavor = flavor, .preedit = true });
        defer f.stop();
        f.child.setTextInput(true, caret);
        try f.waitRecords(.focus_in, 1);
        f.child.setTextInput(false, caret);
        f.child.setTextInput(true, caret);
        f.pumpFor(50);
        try T.expectEqual(@as(usize, 0), f.fake.?.count(.reset));
        try T.expectEqual(@as(usize, 0), f.fake.?.count(.focus_out));
        f.child.setTextInput(false, caret);
        f.child.cancelComposition();
        f.child.setTextInput(true, caret);
        try f.waitRecords(.reset, 1);
        try T.expectEqual(@as(usize, 0), f.fake.?.count(.focus_out));
    }
}

test "window ime: a key still unanswered at a cancel that the daemon then leaves alone types through the keymap" {
    for (flavors) |flavor| {
        var f = try F.start(.{ .flavor = flavor, .preedit = true });
        defer f.stop();
        f.child.setTextInput(true, caret);
        try f.waitRecords(.focus_in, 1);
        try f.fake.?.answer(&.{.{ .delay_ms = 150 }});
        try f.tap(.a);
        f.child.cancelComposition();
        try f.waitText(1);
        var buf: [4]u21 = undefined;
        try T.expectEqualSlices(u21, &.{'a'}, f.texts(&buf));
        try T.expectEqual(@as(usize, 1), f.fake.?.count(.reset));
    }
}

test "window ime: a cancel does nothing with no daemon, with text input off, without focus or without keyboard" {
    {
        var f = try F.start(.{ .preedit = true });
        defer f.stop();
        f.child.setTextInput(true, caret);
        f.child.cancelComposition();
        f.pumpFor(20);
        try T.expectEqual(@as(usize, 0), f.evs.items.len);
    }
    {
        var f = try F.start(.{ .flavor = .fcitx, .preedit = true });
        defer f.stop();
        f.child.cancelComposition();
        f.pumpFor(20);
        try T.expectEqual(@as(usize, 0), f.fake.?.count(.create));
        // Turned on later, the cancel made while it was off is not applied.
        f.child.setTextInput(true, caret);
        try f.waitRecords(.focus_in, 1);
        f.pumpFor(20);
        try T.expectEqual(@as(usize, 0), f.fake.?.count(.reset));
    }
    {
        var f = try F.start(.{ .flavor = .ibus, .preedit = true });
        defer f.stop();
        f.child.setTextInput(true, caret);
        try f.waitRecords(.focus_in, 1);
        try f.rig.setFocus(f.rig.poke.setup.root);
        try f.waitRecords(.focus_out, 1);
        f.child.cancelComposition();
        f.pumpFor(20);
        try T.expectEqual(@as(usize, 0), f.fake.?.count(.reset));
    }
    {
        var f = try F.start(.{ .flavor = .ibus, .keyboard = false });
        defer f.stop();
        f.child.setTextInput(true, caret);
        f.child.cancelComposition();
        f.settle();
        try T.expectEqual(@as(usize, 0), f.fake.?.count(.create));
    }
}

test "window ime: without the preedit option, ibus's commit on focus-out follows the focus event, once" {
    var f = try F.start(.{ .flavor = .ibus, .reset_commits = true });
    defer f.stop();
    f.child.setTextInput(true, caret);
    try f.waitRecords(.focus_in, 1);
    try f.fake.?.emitPreedit("한", 3); // the daemon draws it
    f.pumpFor(20);
    try f.rig.setFocus(f.rig.poke.setup.root);
    try f.waitText(1);
    f.pumpFor(150);
    var focus_at: ?usize = null;
    var text_at: ?usize = null;
    for (f.evs.items, 0..) |e, i| {
        if (e == .focus and !e.focus) focus_at = i;
        if (e == .text) text_at = i;
    }
    try T.expect(focus_at.? < text_at.?);
    var buf: [4]u21 = undefined;
    try T.expectEqualSlices(u21, &.{0xD55C}, f.texts(&buf));
    try T.expectEqual(@as(usize, 0), f.fake.?.count(.reset));
}

test "window ime: without the preedit option, a commit after the focus loss is not typed once text input is off" {
    var f = try F.start(.{ .flavor = .ibus });
    defer f.stop();
    f.child.setTextInput(true, caret);
    try f.waitRecords(.focus_in, 1);
    try f.rig.setFocus(f.rig.poke.setup.root);
    try f.until(struct {
        fn c(x: *F) bool {
            return x.count(.focus) >= 1;
        }
    }.c);
    f.child.setTextInput(false, caret);
    try f.fake.?.emitCommit("한");
    f.pumpFor(100);
    try T.expectEqual(@as(usize, 0), f.count(.text));
}
