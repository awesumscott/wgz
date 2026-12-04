//! Tests of `KeyEvent.char` and of `text` on the Linux windows, driven by XTEST on an Xvfb of the test's own with layouts set by
//! `setxkbmap`: they mirror the Win32 key char and text tests (`surface_win32_tests.zig`).
const std = @import("std");
const input = @import("../input.zig");
const win = @import("window.zig");
const xvfb = @import("xvfb.zig");
const keys = @import("window_keys_tests.zig");
const T = std.testing;

const Fixture = keys.Fixture;
const Key = input.Key;

/// Starts a fixture with its child focused and the keyboard set to `layout` (and `variant`, and `option` where given).
fn start(args: []const []const u8) !Fixture {
    var f = try Fixture.start(true);
    errdefer f.stop();
    try f.rig.setxkbmap(args);
    f.settle();
    try f.focusChild();
    return f;
}

/// What a press of `key` with `held` keys down gives as `char`; the release must say the same.
fn charOf(f: *Fixture, key: Key, held: []const Key) !u21 {
    for (held) |h| try f.press(h, true);
    f.drain();
    try f.press(key, true);
    const down = try f.popKey();
    try T.expect(down.key == key and down.phase == .down);
    try f.press(key, false);
    const up = try f.popKey();
    try T.expect(up.key == key and up.phase == .up);
    try T.expectEqual(down.char, up.char);
    for (held) |h| try f.press(h, false);
    f.drain();
    return down.char;
}

fn expectChar(want: u21, f: *Fixture, key: Key, held: []const Key) !void {
    try T.expectEqual(want, try charOf(f, key, held));
}

test "key char: US layout gives the shifted or unshifted character, the base character under Ctrl, and none for non-printing keys" {
    var f = try start(&.{ "-layout", "us" });
    defer f.stop();

    try expectChar('a', &f, .a, &.{});
    try expectChar('A', &f, .a, &.{.shift_left});
    try expectChar('A', &f, .a, &.{.shift_right});
    try expectChar('1', &f, .digit1, &.{});
    try expectChar('!', &f, .digit1, &.{.shift_left});
    try expectChar(' ', &f, .space, &.{});
    try expectChar('[', &f, .bracket_left, &.{});
    try expectChar('{', &f, .bracket_left, &.{.shift_left});
    try expectChar('+', &f, .numpad_add, &.{}); // the operator keys always type; the digits do with Num Lock on
    // Ctrl does not turn the key into a control code: the DOM's `key` is the base character.
    try expectChar('c', &f, .c, &.{.control_left});
    try expectChar('C', &f, .c, &.{ .control_left, .shift_left });
    // Alt alone keeps the character, and so does Ctrl+Alt on a layout with no AltGr level.
    try expectChar('a', &f, .a, &.{.alt_left});
    try expectChar('a', &f, .a, &.{ .control_left, .alt_left });
    try expectChar('a', &f, .a, &.{.meta_left});
    // Caps Lock is a lock: it turns the letters up, Shift with it turns them down again, and the second press unlocks.
    try f.press(.caps_lock, true);
    try f.press(.caps_lock, false);
    f.drain();
    try expectChar('A', &f, .a, &.{});
    try expectChar('a', &f, .a, &.{.shift_left});
    try expectChar('1', &f, .digit1, &.{}); // the digit row ignores it
    try f.press(.caps_lock, true);
    try f.press(.caps_lock, false);
    f.drain();
    try expectChar('a', &f, .a, &.{});
    // Keys that type nothing: Enter, Tab, Backspace, Escape, Delete, an arrow, F1, the modifiers.
    for ([_]Key{ .enter, .tab, .backspace, .escape, .delete, .arrow_left, .f1, .shift_left, .control_left, .alt_left, .meta_left, .numpad_enter }) |k| {
        try expectChar(0, &f, k, &.{});
        f.drain();
    }
    // A keycode with no key at all.
    try f.rig.fakeKey(8, true);
    f.settle();
    try T.expectEqual(@as(u21, 0), (try f.popKey()).char);
}

test "key char: French layout puts its characters on other keys, shifted digits and AltGr levels included" {
    var f = try start(&.{ "-layout", "fr" });
    defer f.stop();

    // The physical Q key types `a`; the physical key is still `q`.
    try f.press(.q, true);
    const k = try f.popKey();
    try T.expect(k.key == .q and k.char == 'a');
    try f.press(.q, false);
    f.drain();
    try expectChar('A', &f, .q, &.{.shift_left});
    try expectChar('&', &f, .digit1, &.{});
    try expectChar('1', &f, .digit1, &.{.shift_left});
    try expectChar('a', &f, .q, &.{.control_left});
    // AltGr is Mod5, and it is kept: the third level.
    try expectChar('{', &f, .digit4, &.{.alt_right});
    try expectChar('~', &f, .digit2, &.{.alt_right});
    try expectChar('@', &f, .digit0, &.{.alt_right});
    try expectChar(0x20AC, &f, .e, &.{.alt_right}); // the euro sign on AltGr+E
    // The dead circumflex, right of P, types nothing as a key.
    try expectChar(0, &f, .bracket_left, &.{});
    try expectChar(0, &f, .bracket_left, &.{.shift_left}); // dead diaeresis
}

test "key char: German layout swaps Y and Z and has sharp s" {
    var f = try start(&.{ "-layout", "de" });
    defer f.stop();

    try f.press(.y, true);
    const z = try f.popKey();
    try T.expect(z.key == .y and z.char == 'z');
    try f.press(.y, false);
    f.drain();
    try expectChar('y', &f, .z, &.{});
    try expectChar('Z', &f, .y, &.{.shift_left});
    try expectChar(0xDF, &f, .minus, &.{});
    try expectChar('?', &f, .minus, &.{.shift_left});
    try expectChar('@', &f, .q, &.{.alt_right}); // AltGr+Q
    try expectChar('\\', &f, .minus, &.{.alt_right}); // AltGr+sharp s
    try expectChar(0x20AC, &f, .e, &.{.alt_right}); // AltGr+E: the issue's euro
    // Control with AltGr keeps AltGr: the level it selects is still the third.
    try expectChar('@', &f, .q, &.{ .control_left, .alt_right });
}

test "key char: the same key has a different char under each layout, and a layout change is followed" {
    var f = try start(&.{ "-layout", "us" });
    defer f.stop();
    try expectChar('q', &f, .q, &.{});
    try f.rig.setxkbmap(&.{ "-layout", "fr" });
    f.settle();
    try expectChar('a', &f, .q, &.{});
    try f.rig.setxkbmap(&.{ "-layout", "de" });
    f.settle();
    try expectChar('q', &f, .q, &.{});
    try expectChar('z', &f, .y, &.{});
    try f.rig.setxkbmap(&.{ "-layout", "us" });
    f.settle();
    try expectChar('y', &f, .y, &.{});
}

test "key char: two groups, switched by the state's group bits" {
    var f = try start(&.{ "-layout", "us,ru", "-option", "grp:alt_shift_toggle" });
    defer f.stop();
    try expectChar('a', &f, .a, &.{});
    // Alt+Shift switches the group; the key after it is Cyrillic.
    try f.press(.alt_left, true);
    try f.press(.shift_left, true);
    try f.press(.shift_left, false);
    try f.press(.alt_left, false);
    f.drain();
    try expectChar(0x0444, &f, .a, &.{}); // Cyrillic_ef
}

test "key char: a made-up release when focus is lost carries the char too" {
    var f = try start(&.{ "-layout", "us" });
    defer f.stop();
    try f.press(.shift_left, true);
    try f.press(.a, true);
    f.drain();
    try f.rig.setFocus(f.rig.poke.setup.root);
    f.settle();
    var k = try f.popKey();
    try T.expect(k.key == .a and k.phase == .up and k.char == 'A');
    k = try f.popKey();
    try T.expect(k.key == .shift_left and k.char == 0);
}

// ---------------------------------------------------------------- text

/// The `text` events waiting, in order (the other events are dropped).
fn drainText(f: *Fixture, buf: []u21) []const u21 {
    var n: usize = 0;
    while (f.child.input.pop()) |ev| switch (ev) {
        .text => |cp| {
            buf[n] = cp;
            n += 1;
        },
        else => {},
    };
    return buf[0..n];
}

/// Presses and releases `key` with `held` down and returns what it typed.
fn typed(f: *Fixture, buf: []u21, key: Key, held: []const Key) ![]const u21 {
    for (held) |h| try f.press(h, true);
    try f.press(key, true);
    try f.press(key, false);
    for (held) |h| try f.press(h, false);
    return drainText(f, buf);
}

fn expectTyped(want: []const u21, f: *Fixture, key: Key, held: []const Key) !void {
    var buf: [16]u21 = undefined;
    try T.expectEqualSlices(u21, want, try typed(f, &buf, key, held));
}

/// The environment a Compose file is looked for through, kept so a test can change it and put it back.
const Env = struct {
    const names = [_][:0]const u8{ "XCOMPOSEFILE", "HOME", "LC_ALL", "LC_CTYPE", "LANG" };
    saved: [names.len]?[:0]u8,

    fn save() !Env {
        var e: Env = .{ .saved = @splat(null) };
        for (names, 0..) |n, i| if (std.c.getenv(n)) |v| {
            e.saved[i] = try T.allocator.dupeSentinel(u8, std.mem.span(v), 0);
        };
        return e;
    }

    fn restore(self: *Env) void {
        for (names, 0..) |n, i| {
            xvfb.restoreEnv(n, self.saved[i]);
            if (self.saved[i]) |v| T.allocator.free(v);
        }
    }

    /// No Compose file anywhere: `XCOMPOSEFILE` and `LC_CTYPE` empty, `HOME` the (empty) directory `home`, and a locale with no entry.
    fn none(home: [:0]const u8) void {
        xvfb.setEnv("XCOMPOSEFILE", "");
        xvfb.setEnv("HOME", home);
        xvfb.setEnv("LC_ALL", "xx_XX.UTF-8");
        xvfb.setEnv("LC_CTYPE", "");
        xvfb.setEnv("LANG", "");
    }

    /// The system Compose file of the US locale only.
    fn system(home: [:0]const u8) void {
        none(home);
        xvfb.setEnv("LC_ALL", "en_US.UTF-8");
    }
};

/// A directory of the test's own under `.zig-cache/tmp`, as a path the process can use from its working directory.
const Tmp = struct {
    dir: T.TmpDir,
    path: [:0]u8,

    fn make() !Tmp {
        var t: Tmp = .{ .dir = T.tmpDir(.{}), .path = undefined };
        t.path = try std.fmt.allocPrintSentinel(T.allocator, ".zig-cache/tmp/{s}", .{t.dir.sub_path}, 0);
        return t;
    }

    fn file(self: *Tmp, name: []const u8, data: []const u8) ![:0]u8 {
        try self.dir.dir.writeFile(T.io, .{ .sub_path = name, .data = data });
        return std.fmt.allocPrintSentinel(T.allocator, "{s}/{s}", .{ self.path, name }, 0);
    }

    fn cleanup(self: *Tmp) void {
        T.allocator.free(self.path);
        self.dir.cleanup();
    }
};

test "text: nothing without setTextInput, and then keys type as the layout says" {
    var env = try Env.save();
    defer env.restore();
    var tmp = try Tmp.make();
    defer tmp.cleanup();
    Env.system(tmp.path);
    var f = try start(&.{ "-layout", "us" });
    defer f.stop();

    try expectTyped(&.{}, &f, .a, &.{}); // off by default; the keys still arrive
    f.child.setTextInput(true, .{ .x = 10, .y = 20, .width = 2, .height = 16 });
    try expectTyped(&.{'a'}, &f, .a, &.{});
    try expectTyped(&.{'A'}, &f, .a, &.{.shift_left});
    try expectTyped(&.{'!'}, &f, .digit1, &.{.shift_right});
    try expectTyped(&.{' '}, &f, .space, &.{});
    try expectTyped(&.{'+'}, &f, .numpad_add, &.{});
    f.child.setTextInput(true, .{ .x = 30, .y = 40, .width = 2, .height = 16 }); // moving the caret keeps it on
    try expectTyped(&.{'b'}, &f, .b, &.{});
    f.child.setTextInput(false, .{});
    try expectTyped(&.{}, &f, .a, &.{});
}

test "text: the key comes first, then its text, and a held key types on every repeat" {
    var env = try Env.save();
    defer env.restore();
    var tmp = try Tmp.make();
    defer tmp.cleanup();
    Env.system(tmp.path);
    var f = try start(&.{ "-layout", "us" });
    defer f.stop();
    f.child.setTextInput(true, .{});
    try f.press(.a, true);
    const k = try f.popKey();
    try T.expect(k.key == .a and k.phase == .down);
    const ev = f.child.input.pop() orelse return error.NoEvent;
    try T.expectEqual(@as(u21, 'a'), ev.text);
    var texts: usize = 0;
    for (0..60) |_| {
        f.host.wait(50);
        _ = f.host.pump();
        while (f.child.input.pop()) |e| switch (e) {
            .key => |r| try T.expect(r.repeat),
            .text => |cp| {
                try T.expectEqual(@as(u21, 'a'), cp);
                texts += 1;
            },
            else => {},
        };
        if (texts >= 3) break;
    }
    try T.expect(texts >= 3); // the repeats typed
    try f.press(.a, false);
    var up = false;
    while (f.child.input.pop()) |e| switch (e) {
        .key => |r| {
            try T.expect(r.key == .a);
            if (r.phase == .up) up = true;
        },
        .text => try T.expect(!up), // a release types nothing, and nothing follows it
        else => {},
    };
    try T.expect(up);
}

test "text: the layouts type their own characters, AltGr and Shift included" {
    var env = try Env.save();
    defer env.restore();
    var tmp = try Tmp.make();
    defer tmp.cleanup();
    Env.system(tmp.path);
    var f = try start(&.{ "-layout", "us" });
    defer f.stop();
    f.child.setTextInput(true, .{});

    try f.rig.setxkbmap(&.{ "-layout", "fr" });
    f.settle();
    try f.rig.fakeKey(38, true); // keycode 38 is the key that types `a` on US
    try f.rig.fakeKey(38, false);
    f.settle();
    var buf: [8]u21 = undefined;
    try T.expectEqualSlices(u21, &.{'q'}, drainText(&f, &buf));
    try expectTyped(&.{'a'}, &f, .q, &.{});
    try expectTyped(&.{0x20AC}, &f, .e, &.{.alt_right});

    try f.rig.setxkbmap(&.{ "-layout", "de" });
    f.settle();
    try expectTyped(&.{0x20AC}, &f, .e, &.{.alt_right}); // AltGr+E under de
    try expectTyped(&.{'z'}, &f, .y, &.{});
    try expectTyped(&.{0xDF}, &f, .minus, &.{});

    try f.rig.setxkbmap(&.{ "-layout", "us" });
    f.settle();
    try expectTyped(&.{'y'}, &f, .y, &.{});
}

test "text: Ctrl, Alt and Super type nothing, and control characters never arrive" {
    var env = try Env.save();
    defer env.restore();
    var tmp = try Tmp.make();
    defer tmp.cleanup();
    Env.system(tmp.path);
    var f = try start(&.{ "-layout", "us" });
    defer f.stop();
    f.child.setTextInput(true, .{});

    try expectTyped(&.{}, &f, .a, &.{.control_left});
    try expectTyped(&.{}, &f, .a, &.{.alt_left});
    try expectTyped(&.{}, &f, .a, &.{.meta_left});
    try expectTyped(&.{}, &f, .a, &.{ .control_right, .shift_left });
    // Enter, Tab, Backspace, Escape, Delete: their keysyms have control codes, which are not text.
    for ([_]Key{ .enter, .tab, .backspace, .escape, .delete, .numpad_enter, .arrow_left, .f1, .shift_left }) |k| {
        try expectTyped(&.{}, &f, k, &.{});
        f.drain();
    }
    try expectTyped(&.{' '}, &f, .space, &.{}); // space is
    try expectTyped(&.{'a'}, &f, .a, &.{}); // and typing goes on
    try f.rig.fakeKey(8, true); // a keycode with no symbol
    try f.rig.fakeKey(8, false);
    f.settle();
    var buf: [4]u21 = undefined;
    try T.expectEqual(@as(usize, 0), drainText(&f, &buf).len);
}

test "text: a dead key and the next key compose through the system Compose file" {
    var env = try Env.save();
    defer env.restore();
    var tmp = try Tmp.make();
    defer tmp.cleanup();
    Env.system(tmp.path);
    var f = try start(&.{ "-layout", "us", "-variant", "intl" });
    defer f.stop();
    f.child.setTextInput(true, .{});

    try expectTyped(&.{}, &f, .quote, &.{}); // dead acute alone types nothing
    try expectTyped(&.{0xE9}, &f, .e, &.{}); // and the e after it is é
    try expectTyped(&.{'e'}, &f, .e, &.{}); // the sequence is over
    try expectTyped(&.{}, &f, .quote, &.{});
    try expectTyped(&.{'\''}, &f, .space, &.{}); // dead acute and space is the apostrophe
    try expectTyped(&.{}, &f, .quote, &.{});
    try expectTyped(&.{0xC9}, &f, .e, &.{.shift_left}); // Shift is held through the second key: É
    try expectTyped(&.{}, &f, .quote, &.{}); // a letter the sequence has nothing for cancels it
    try expectTyped(&.{}, &f, .x, &.{});
    try expectTyped(&.{'x'}, &f, .x, &.{});
    // A sequence in progress is dropped when focus is lost.
    try expectTyped(&.{}, &f, .quote, &.{});
    try f.rig.setFocus(f.rig.poke.setup.root);
    f.settle();
    f.drain();
    try f.focusChild();
    try expectTyped(&.{'e'}, &f, .e, &.{});
    // And when text input is off, so a dead key typed then does not leak into the text typed later.
    f.child.setTextInput(false, .{});
    try expectTyped(&.{}, &f, .quote, &.{});
    f.child.setTextInput(true, .{});
    try expectTyped(&.{'e'}, &f, .e, &.{});
}

test "text: a Compose key sequence from the system file types its result" {
    var env = try Env.save();
    defer env.restore();
    var tmp = try Tmp.make();
    defer tmp.cleanup();
    Env.system(tmp.path);
    var f = try start(&.{ "-layout", "us", "-option", "compose:ralt" });
    defer f.stop();
    f.child.setTextInput(true, .{});

    var buf: [8]u21 = undefined;
    for ([_]Key{ .alt_right, .quote, .e }) |k| {
        try f.press(k, true);
        try f.press(k, false);
    }
    try T.expectEqualSlices(u21, &.{0xE9}, drainText(&f, &buf)); // <Multi_key> <apostrophe> <e>
    for ([_]Key{ .alt_right, .o, .c }) |k| {
        try f.press(k, true);
        try f.press(k, false);
    }
    try T.expectEqualSlices(u21, &.{0xA9}, drainText(&f, &buf)); // <Multi_key> <o> <c>: the copyright sign
    // The Compose key alone, and with a key that is no sequence of it, types nothing; the rest types itself.
    try expectTyped(&.{}, &f, .alt_right, &.{});
    try expectTyped(&.{}, &f, .f1, &.{});
    try expectTyped(&.{'x'}, &f, .x, &.{});
}

test "text: XCOMPOSEFILE, then ~/.XCompose, then the locale's file" {
    var env = try Env.save();
    defer env.restore();
    var tmp = try Tmp.make();
    defer tmp.cleanup();
    const mine = try tmp.file("Compose", "<dead_acute> <e> : \"\\x41\\x42\"\n<dead_acute> <a> : \"\\303\\240\" agrave\n");
    defer T.allocator.free(mine);
    const home = try tmp.file(".XCompose", "include \"%L\"\n<dead_acute> <e> : \"home\"\n");
    defer T.allocator.free(home);
    Env.system(tmp.path); // HOME has a .XCompose now, which includes the system file

    {
        var f = try start(&.{ "-layout", "us", "-variant", "intl" });
        defer f.stop();
        f.child.setTextInput(true, .{});
        try expectTyped(&.{}, &f, .quote, &.{});
        try expectTyped(&.{ 'h', 'o', 'm', 'e' }, &f, .e, &.{}); // ~/.XCompose wins its own line
        try expectTyped(&.{}, &f, .quote, &.{});
        try expectTyped(&.{0xE1}, &f, .a, &.{}); // and the system file, through %L, gives the rest
    }

    xvfb.setEnv("XCOMPOSEFILE", mine);
    var f = try start(&.{ "-layout", "us", "-variant", "intl" });
    defer f.stop();
    f.child.setTextInput(true, .{});
    try expectTyped(&.{}, &f, .quote, &.{});
    try expectTyped(&.{ 'A', 'B' }, &f, .e, &.{}); // XCOMPOSEFILE, ahead of ~/.XCompose
    try expectTyped(&.{}, &f, .quote, &.{});
    try expectTyped(&.{0xE0}, &f, .a, &.{}); // a string of raw bytes, and a keysym result beside it
}

test "text: without a Compose file a dead key types nothing and the next key types itself" {
    var env = try Env.save();
    defer env.restore();
    var tmp = try Tmp.make();
    defer tmp.cleanup();
    Env.none(tmp.path);
    var f = try start(&.{ "-layout", "us", "-variant", "intl" });
    defer f.stop();
    f.child.setTextInput(true, .{});
    try expectTyped(&.{}, &f, .quote, &.{});
    try expectTyped(&.{'e'}, &f, .e, &.{});
    try expectTyped(&.{'a'}, &f, .a, &.{});
    try T.expect(f.child.compose == null and f.child.compose_tried);
}

test "text: setTextInput from another thread is safe and gates at once" {
    var env = try Env.save();
    defer env.restore();
    var tmp = try Tmp.make();
    defer tmp.cleanup();
    Env.system(tmp.path);
    var f = try start(&.{ "-layout", "us" });
    defer f.stop();
    const Worker = struct {
        fn run(child: *win.ChildWindow, enabled: bool, rounds: usize) void {
            for (0..rounds) |i| child.setTextInput(i % 2 == 0, .{ .x = @floatFromInt(i), .y = 5, .width = 2, .height = 12 });
            child.setTextInput(enabled, .{});
        }
    };
    var t = try std.Thread.spawn(.{}, Worker.run, .{ f.child, true, 200 });
    t.join();
    try expectTyped(&.{'x'}, &f, .x, &.{}); // on, without the window thread having done anything

    t = try std.Thread.spawn(.{}, Worker.run, .{ f.child, false, 201 });
    t.join();
    try expectTyped(&.{}, &f, .x, &.{}); // off at once
}

test "text: with keyboard off setTextInput does nothing" {
    var env = try Env.save();
    defer env.restore();
    var tmp = try Tmp.make();
    defer tmp.cleanup();
    Env.system(tmp.path);
    var f = try Fixture.start(false);
    defer f.stop();
    f.child.setTextInput(true, .{ .x = 1, .y = 2, .width = 3, .height = 4 });
    try T.expect(!f.child.text_on.load(.acquire));
    try f.rig.setFocus(f.child.window);
    f.settle();
    try f.press(.a, true);
    try f.press(.a, false);
    try f.expectEmpty();
}
