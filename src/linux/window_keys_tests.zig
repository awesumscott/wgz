//! Tests of keys and focus on the Linux windows, driven by XTEST on an Xvfb of the test's own: they mirror the Win32 key and focus
//! tests (`surface_win32_tests.zig`) one for one.
const std = @import("std");
const input = @import("../input.zig");
const x11 = @import("x11.zig");
const win = @import("window.zig");
const xtest_rig = @import("xtest_rig.zig");
const T = std.testing;

const HostWindow = win.HostWindow;
const ChildWindow = win.ChildWindow;

/// A server, a visible host and a child of it that reads the keyboard (or not), with what it said while being made already drained.
pub const Fixture = struct {
    rig: *xtest_rig.Rig,
    host: *HostWindow,
    child: *ChildWindow,

    pub fn start(keyboard: bool) !Fixture {
        const rig = try xtest_rig.Rig.start(.{});
        errdefer rig.stop();
        const host = try HostWindow.create(T.allocator, "keys", 200, 100, true, .x11);
        errdefer host.destroy();
        const child = try ChildWindow.create(T.allocator, .{ .host = host }, .{ .width = 200, .height = 100, .keyboard = keyboard });
        errdefer child.destroy();
        host.attach(child);
        var f: Fixture = .{ .rig = rig, .host = host, .child = child };
        f.settle();
        f.drain();
        return f;
    }

    pub fn stop(self: *Fixture) void {
        self.child.destroy();
        self.host.destroy();
        self.rig.stop();
    }

    /// Everything the server has sent so far is handled.
    pub fn settle(self: *Fixture) void {
        for (0..3) |_| { // the second and third catch what handling the first caused
            self.host.conn.sync() catch {};
            _ = self.host.pump();
        }
    }

    pub fn drain(self: *Fixture) void {
        while (self.child.input.pop()) |_| {}
    }

    /// Injects the key and waits for the server's events to arrive.
    pub fn press(self: *Fixture, key: input.Key, down: bool) !void {
        try self.rig.fakeKeyOf(key, down);
        self.settle();
    }

    pub fn popKey(self: *Fixture) !input.KeyEvent {
        const ev = self.child.input.pop() orelse return error.NoEvent;
        return switch (ev) {
            .key => |k| k,
            else => error.NotAKey,
        };
    }

    pub fn popFocus(self: *Fixture) !bool {
        const ev = self.child.input.pop() orelse return error.NoEvent;
        return switch (ev) {
            .focus => |f| f,
            else => error.NotFocus,
        };
    }

    pub fn expectEmpty(self: *Fixture) !void {
        try T.expect(self.child.input.pop() == null);
    }

    /// Gives the child the focus the way a window manager gives it to the host, and drains the focus event.
    pub fn focusChild(self: *Fixture) !void {
        try self.rig.setFocus(self.child.window);
        self.settle();
        try T.expect(try self.popFocus());
    }
};

test "keys: the physical key and phase come from the keycode, under us and under fr" {
    var f = try Fixture.start(true);
    defer f.stop();
    try f.focusChild();

    try f.rig.fakeKey(38, true); // evdev 30
    f.settle();
    var k = try f.popKey();
    try T.expect(k.key == .a and k.phase == .down and !k.repeat);
    try f.rig.fakeKey(38, false);
    f.settle();
    k = try f.popKey();
    try T.expect(k.key == .a and k.phase == .up and !k.repeat);

    // The same key on an AZERTY layout, where it types "q": the physical key is still `a`.
    try f.rig.setxkbmap(&.{ "-layout", "fr" });
    f.settle();
    try f.rig.fakeKey(38, true);
    f.settle();
    try T.expectEqual(input.Key.a, (try f.popKey()).key);
    try f.rig.fakeKey(38, false);
    f.settle();
    try T.expectEqual(input.Key.a, (try f.popKey()).key);
    try f.expectEmpty();
}

test "keys: every key reaches the window as itself, and extended pairs differ" {
    var f = try Fixture.start(true);
    defer f.stop();
    try f.focusChild();
    for (std.enums.values(input.Key)) |key| {
        if (key == .unidentified) continue;
        try f.press(key, true);
        try f.press(key, false);
        const down = try f.popKey();
        try T.expect(down.key == key and down.phase == .down);
        try T.expect((try f.popKey()).phase == .up);
    }
    try f.expectEmpty();
    // Keys the table does not name are unidentified, and still arrive.
    try f.rig.fakeKey(8 + 0, true); // evdev 0
    f.settle();
    try T.expectEqual(input.Key.unidentified, (try f.popKey()).key);
    try f.rig.fakeKey(8 + 0, false);
    f.settle();
    try T.expect((try f.popKey()).phase == .up);
}

test "keys: a held key repeats as downs with repeat set, and has one up" {
    var f = try Fixture.start(true);
    defer f.stop();
    try f.focusChild();
    try f.press(.a, true);
    var repeats: usize = 0;
    for (0..60) |_| {
        f.host.wait(50);
        _ = f.host.pump();
        while (f.child.input.pop()) |ev| switch (ev) {
            .key => |k| {
                try T.expect(k.key == .a and k.phase == .down);
                if (k.repeat) repeats += 1;
            },
            else => {},
        };
        if (repeats >= 3) break;
    }
    try T.expect(repeats >= 3);
    try f.press(.a, false);
    var ups: usize = 0;
    while (f.child.input.pop()) |ev| switch (ev) {
        .key => |k| {
            if (k.phase == .up) ups += 1 else try T.expect(k.repeat);
        },
        else => {},
    };
    try T.expectEqual(@as(usize, 1), ups);
}

test "keys: modifiers are the state after the event" {
    var f = try Fixture.start(true);
    defer f.stop();
    try f.focusChild();

    // Shift reports itself on its own press, the keys under it carry it, and its release clears it.
    try f.press(.shift_left, true);
    var k = try f.popKey();
    try T.expect(k.key == .shift_left and k.mods.shift and !k.mods.ctrl);
    try f.press(.a, true);
    try T.expect((try f.popKey()).mods.shift);
    try f.press(.a, false);
    try T.expect((try f.popKey()).mods.shift);
    try f.press(.shift_left, false);
    k = try f.popKey();
    try T.expect(k.key == .shift_left and !k.mods.shift);

    // Two Shifts: the first release leaves it set.
    try f.press(.shift_left, true);
    try f.press(.shift_right, true);
    try f.press(.shift_left, false);
    f.drain();
    try f.press(.a, true);
    try T.expect((try f.popKey()).mods.shift);
    try f.press(.a, false);
    try f.press(.shift_right, false);
    f.drain();

    // Ctrl, Alt and Super, and Caps Lock, which toggles.
    try f.press(.control_right, true);
    try T.expect((try f.popKey()).mods.ctrl);
    try f.press(.alt_left, true);
    k = try f.popKey();
    try T.expect(k.mods.ctrl and k.mods.alt and !k.mods.super);
    try f.press(.meta_left, true);
    try T.expect((try f.popKey()).mods.super);
    try f.press(.meta_left, false);
    try f.press(.alt_left, false);
    try f.press(.control_right, false);
    _ = try f.popKey();
    _ = try f.popKey();
    k = try f.popKey();
    try T.expect(k.key == .control_right and !k.mods.ctrl);
    f.drain();
    try f.press(.caps_lock, true);
    try T.expect((try f.popKey()).mods.caps);
    try f.press(.caps_lock, false);
    try T.expect((try f.popKey()).mods.caps);
    try f.press(.a, true);
    try T.expect((try f.popKey()).mods.caps);
    try f.press(.a, false);
    f.drain();
    try f.press(.caps_lock, true); // locked now, and turned off by the release
    try T.expect((try f.popKey()).mods.caps);
    try f.press(.caps_lock, false);
    try T.expect(!(try f.popKey()).mods.caps);

    // AltGr (Mod5 on a French keyboard) is none of the five, and Num Lock is not one either.
    try f.rig.setxkbmap(&.{ "-layout", "fr" });
    f.settle();
    try f.press(.alt_right, true);
    k = try f.popKey();
    try T.expect(k.key == .alt_right and !k.mods.alt and !k.mods.ctrl);
    try f.press(.alt_right, false);
    try f.press(.num_lock, true);
    try T.expectEqual(input.Mods{}, (try f.popKey()).mods);
}

test "keys: a changed keyboard mapping is followed" {
    var f = try Fixture.start(true);
    defer f.stop();
    try f.focusChild();
    // With ctrl:nocaps the Caps Lock key is another Control: it is `caps_lock` still, and now carries ctrl and no caps.
    try f.rig.setxkbmap(&.{ "-option", "ctrl:nocaps" });
    f.settle();
    try f.press(.caps_lock, true);
    const k = try f.popKey();
    try T.expect(k.key == .caps_lock and k.mods.ctrl and !k.mods.caps);
    try f.press(.caps_lock, false);
    try T.expect(!(try f.popKey()).mods.ctrl);
}

test "focus: gaining and losing it is reported" {
    var f = try Fixture.start(true);
    defer f.stop();
    try f.rig.setFocus(f.child.window);
    f.settle();
    try T.expect(try f.popFocus());
    try f.expectEmpty();
    try f.rig.setFocus(f.rig.poke.setup.root);
    f.settle();
    try T.expect(!(try f.popFocus()));
    try f.expectEmpty();
}

test "focus: the host getting it hands it to the child, which reports it" {
    var f = try Fixture.start(true);
    defer f.stop();
    try f.rig.setFocus(f.host.window);
    f.settle();
    try T.expect(try f.popFocus());
    try T.expectEqual(f.child.window, try f.rig.focus());
    try f.expectEmpty();
    // A key goes to the child.
    try f.press(.a, true);
    try T.expectEqual(input.Key.a, (try f.popKey()).key);
    try f.press(.a, false);
    f.drain();
    // The host losing focus to another window is the child losing it.
    try f.rig.setFocus(f.rig.poke.setup.root);
    f.settle();
    try T.expect(!(try f.popFocus()));
    try T.expect(!f.host.focused);
}

test "focus: a child made while the host has it takes it" {
    const rig = try xtest_rig.Rig.start(.{});
    defer rig.stop();
    const host = try HostWindow.create(T.allocator, "keys", 200, 100, true, .x11);
    defer host.destroy();
    try rig.setFocus(host.window);
    host.conn.sync() catch {};
    _ = host.pump();
    try T.expect(host.focused);
    const child = try ChildWindow.create(T.allocator, .{ .host = host }, .{ .width = 200, .height = 100, .keyboard = true });
    defer child.destroy();
    host.attach(child);
    try T.expectEqual(child.window, try rig.focus());
    host.conn.sync() catch {};
    _ = host.pump();
    var saw = false;
    while (child.input.pop()) |ev| switch (ev) {
        .focus => |g| saw = g,
        else => {},
    };
    try T.expect(saw);
}

test "focus: takeFocus, for a pointer going down on the window, moves the input focus to it" {
    var f = try Fixture.start(true);
    defer f.stop();
    try T.expect(try f.rig.focus() != f.child.window);
    f.child.takeFocus();
    f.settle();
    try T.expect(try f.popFocus());
    try T.expectEqual(f.child.window, try f.rig.focus());
}

test "focus: a pointer going down on a keyboard child takes the focus, and on one without keyboard does not" {
    var f = try Fixture.start(true);
    defer f.stop();
    try T.expect(try f.rig.focus() != f.child.window);
    try f.rig.move(20, 20);
    try f.rig.button(1, true);
    try f.rig.button(1, false);
    f.settle();
    try T.expectEqual(f.child.window, try f.rig.focus());
    var saw = false;
    while (f.child.input.pop()) |ev| switch (ev) {
        .focus => |g| saw = g,
        else => {},
    };
    try T.expect(saw);

    var off = try Fixture.start(false);
    defer off.stop();
    try off.rig.move(20, 20);
    try off.rig.button(1, true);
    try off.rig.button(1, false);
    off.settle();
    try T.expect(try off.rig.focus() != off.child.window);
}

test "focus: keys still down when focus is lost are released before the focus event" {
    var f = try Fixture.start(true);
    defer f.stop();
    try f.focusChild();
    try f.press(.shift_left, true);
    try f.press(.a, true);
    try f.press(.b, true);
    try f.press(.b, false);
    f.drain();
    // a and shift_left are down.
    try f.rig.setFocus(f.rig.poke.setup.root);
    f.settle();
    var k = try f.popKey();
    try T.expect(k.key == .a and k.phase == .up and !k.repeat and k.mods.shift);
    k = try f.popKey();
    try T.expect(k.key == .shift_left and k.phase == .up and !k.mods.shift);
    try T.expect(!(try f.popFocus()));
    try f.expectEmpty();
    // The real releases go elsewhere; nothing is released twice, and a second loss reports only focus.
    try f.press(.a, false);
    try f.press(.shift_left, false);
    try f.expectEmpty();
    try f.focusChild();
    try f.rig.setFocus(f.rig.poke.setup.root);
    f.settle();
    try T.expect(!(try f.popFocus()));
    // A key released normally is not released again.
    try f.focusChild();
    try f.press(.c, true);
    try f.press(.c, false);
    _ = try f.popKey();
    _ = try f.popKey();
    try f.rig.setFocus(f.rig.poke.setup.root);
    f.settle();
    try T.expect(!(try f.popFocus()));
    try f.expectEmpty();
}

test "focus: a grab takes the keyboard away, releasing keys and sending no focus event" {
    var f = try Fixture.start(true);
    defer f.stop();
    try f.focusChild();
    try f.press(.a, true);
    f.drain();
    try f.rig.grab(f.rig.poke.setup.root);
    f.settle();
    const k = try f.popKey();
    try T.expect(k.key == .a and k.phase == .up);
    try f.expectEmpty();
    // Keys during the grab go to the grabber; when it ends the window has the focus again, silently.
    try f.press(.b, true);
    try f.press(.b, false);
    try f.rig.ungrab();
    f.settle();
    try f.expectEmpty();
    try f.press(.c, true);
    try T.expectEqual(input.Key.c, (try f.popKey()).key);
}

test "keyboard off (the default): no key or focus events, no focus grab" {
    var f = try Fixture.start(false);
    defer f.stop();
    try T.expect(f.child.xkb == null);
    f.child.takeFocus();
    f.settle();
    try T.expect(try f.rig.focus() != f.child.window);
    try f.rig.setFocus(f.child.window);
    f.settle();
    try f.press(.a, true);
    try f.press(.a, false);
    try f.rig.setFocus(f.host.window);
    f.settle();
    try T.expectEqual(f.host.window, try f.rig.focus()); // the host's focus is left where it is
    try f.rig.setFocus(f.rig.poke.setup.root);
    f.settle();
    try f.expectEmpty();
}

test "a child of a foreign window reads keys and focus on its own connection" {
    const rig = try xtest_rig.Rig.start(.{});
    defer rig.stop();
    const parent = try rig.poke.allocId();
    try rig.poke.createWindow(.{ .id = parent, .parent = rig.poke.setup.root, .width = 200, .height = 100 });
    try rig.poke.mapWindow(parent);
    try rig.poke.sync();
    const child = try ChildWindow.create(T.allocator, .{ .x11 = .{ .display = rig.srv.display(), .window = parent } }, .{ .width = 200, .height = 100, .keyboard = true });
    defer child.destroy();
    while (child.input.pop()) |_| {}
    try rig.setFocus(child.window);
    try rig.fakeKeyOf(.z, true);
    try child.conn.sync();
    try T.expect(child.pump());
    try T.expect((child.input.pop() orelse return error.NoEvent).focus);
    const k = (child.input.pop() orelse return error.NoEvent).key;
    try T.expect(k.key == .z and k.phase == .down);
}
