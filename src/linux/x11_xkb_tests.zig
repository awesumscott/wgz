//! Tests of `x11_xkb.zig`: the encoders and the modifier arithmetic on bytes, the extension against an Xvfb of the test's own.
const std = @import("std");
const input = @import("../input.zig");
const x11 = @import("x11.zig");
const xkb = @import("x11_xkb.zig");
const rig_ = @import("keys_rig.zig");
const T = std.testing;

fn encoded(comptime enc: anytype, args: anytype) ![]u8 {
    var out: std.Io.Writer.Allocating = .init(T.allocator);
    errdefer out.deinit();
    try @call(.auto, enc, .{&out.writer} ++ args);
    return out.toOwnedSlice();
}

test "the requests encode to their wire form" {
    const q = try encoded(xkb.encodeQueryExtension, .{"XKEYBOARD"});
    defer T.allocator.free(q);
    try T.expectEqualSlices(u8, &.{ 98, 0, 5, 0, 9, 0, 0, 0 }, q[0..8]);
    try T.expectEqualStrings("XKEYBOARD\x00\x00\x00", q[8..]);

    const u = try encoded(xkb.encodeUseExtension, .{@as(u8, 135)});
    defer T.allocator.free(u);
    try T.expectEqualSlices(u8, &.{ 135, 0, 2, 0, 1, 0, 0, 0 }, u);

    const f = try encoded(xkb.encodePerClientFlags, .{@as(u8, 135)});
    defer T.allocator.free(f);
    try T.expectEqual(@as(usize, 28), f.len);
    try T.expectEqualSlices(u8, &.{ 135, 21, 7, 0, 0, 1, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0 }, f[0..16]);
    try T.expectEqualSlices(u8, &(@as([12]u8, @splat(0))), f[16..]);

    const g = try encoded(xkb.encodeGetModifierMap, .{@as(u8, 135)});
    defer T.allocator.free(g);
    try T.expectEqual(@as(usize, 28), g.len);
    try T.expectEqualSlices(u8, &.{ 135, 8, 7, 0, 0, 1, 0, 0, 4, 0 }, g[0..10]);
    try T.expectEqualSlices(u8, &.{ 8, 248 }, g[22..24]);

    const s = try encoded(xkb.encodeSelectEvents, .{@as(u8, 135)});
    defer T.allocator.free(s);
    try T.expectEqualSlices(u8, &.{ 135, 1, 4, 0, 0, 1, 3, 0, 0, 0, 3, 0, 0, 0, 0, 0 }, s);

    var small: [16]u8 = undefined;
    var w: std.Io.Writer = .fixed(&small);
    const long: [300000]u8 = @splat('x');
    try T.expectError(error.RequestTooLong, xkb.encodeQueryExtension(&w, &long));
}

test "a modifier-map reply is parsed, and a wrong or cut one is refused" {
    var reply: [48]u8 = @splat(0);
    reply[0] = 1;
    std.mem.writeInt(u16, reply[12..14], 1 << 2, .little);
    reply[33] = 3;
    @memcpy(reply[40..46], &[_]u8{ 50, 1, 66, 2, 133, 0x40 });
    var map: [256]u8 = @splat(0xFF);
    try T.expect(xkb.parseModifierMap(&reply, &map));
    try T.expectEqual(@as(u8, 1), map[50]);
    try T.expectEqual(@as(u8, 2), map[66]);
    try T.expectEqual(@as(u8, 0x40), map[133]);
    try T.expectEqual(@as(u8, 0), map[51]); // not listed: no modifier

    try T.expect(!xkb.parseModifierMap(reply[0..39], &map)); // short header
    try T.expect(!xkb.parseModifierMap(reply[0..45], &map)); // pairs cut off
    reply[33] = 9;
    try T.expect(!xkb.parseModifierMap(&reply, &map)); // more pairs than bytes
    reply[33] = 3;
    std.mem.writeInt(u16, reply[12..14], 0, .little);
    try T.expect(!xkb.parseModifierMap(&reply, &map)); // no modifier map in it
    std.mem.writeInt(u16, reply[12..14], 1 << 2, .little);
    reply[0] = 0;
    try T.expect(!xkb.parseModifierMap(&reply, &map)); // an error packet
}

test "state bits become the five modifiers wgz reports" {
    try T.expectEqual(input.Mods{}, xkb.modsFromBits(0));
    const m = xkb.modsFromBits(xkb.mod.shift | xkb.mod.control | xkb.mod.mod1 | xkb.mod.mod4 | xkb.mod.lock);
    try T.expect(m.shift and m.ctrl and m.alt and m.super and m.caps);
    // Mod2 (Num Lock), Mod3 and Mod5 (AltGr) are none of them.
    try T.expectEqual(input.Mods{}, xkb.modsFromBits(0x10 | 0x20 | 0x80));
}

test "bitsAfter: a modifier shows on its own press and clears on its release unless another held key carries it" {
    const s = xkb.mod.shift;
    try T.expectEqual(s, xkb.bitsAfter(0, s, true, 0)); // press Shift
    try T.expectEqual(@as(u8, 0), xkb.bitsAfter(s, s, false, 0)); // release
    try T.expectEqual(s, xkb.bitsAfter(s, s, false, s)); // the other Shift is still down
    try T.expectEqual(s, xkb.bitsAfter(s, 0, true, s)); // a key with no modifier changes nothing
    const l = xkb.mod.lock;
    try T.expectEqual(l, xkb.bitsAfter(0, l, true, 0)); // Caps Lock locks at its press
    try T.expectEqual(l, xkb.bitsAfter(l, l, false, 0)); // and its release leaves it
}

test "keyEvent tracks held keys: repeats, two keys with one modifier, release of all" {
    var x: xkb.Xkb = .{ .opcode = 0, .first_event = 87, .detectable = true };
    try T.expect(x.isKeyboardChange(87, 0) and x.isKeyboardChange(87, 1));
    try T.expect(!x.isKeyboardChange(87, 2) and !x.isKeyboardChange(88, 1));
    x.modmap[50] = xkb.mod.shift;
    x.modmap[62] = xkb.mod.shift;
    var r = x.keyEvent(50, true, 0);
    try T.expect(!r.repeat and r.mods.shift);
    r = x.keyEvent(50, true, 1);
    try T.expect(r.repeat and r.mods.shift);
    r = x.keyEvent(62, true, 1);
    try T.expect(!r.repeat and r.mods.shift);
    r = x.keyEvent(50, false, 1); // the right Shift keeps it
    try T.expect(!r.repeat and r.mods.shift);
    r = x.keyEvent(62, false, x.bits); // a made-up release from the state the last event left
    try T.expect(!r.mods.shift);
    r = x.keyEvent(38, true, 0);
    try T.expect(!r.repeat);
    // Caps Lock: on at the press, and a press while on turns it off at the release (a repeat in between changes nothing).
    x.modmap[66] = xkb.mod.lock;
    try T.expect(x.keyEvent(66, true, 0).mods.caps);
    try T.expect(x.keyEvent(66, false, xkb.mod.lock).mods.caps);
    try T.expect(x.keyEvent(66, true, xkb.mod.lock).mods.caps);
    try T.expect(x.keyEvent(66, true, xkb.mod.lock).mods.caps);
    try T.expect(!x.keyEvent(66, false, xkb.mod.lock).mods.caps);
    try T.expect(x.keyEvent(66, true, 0).mods.caps);
    x.releaseAll();
    r = x.keyEvent(38, true, 0);
    try T.expect(!r.repeat);
}

test "against a server: detectable repeat is on and the modifier map is the keyboard's" {
    const rig = try rig_.Rig.start();
    defer rig.stop();
    var conn = try x11.Conn.connect(T.allocator, .{ .display = rig.srv.display(), .authority_file = "/nonexistent/Xauthority" });
    defer conn.deinit();
    var x = try xkb.Xkb.init(&conn);
    try T.expect(x.detectable);
    try T.expectEqual(xkb.mod.shift, x.modmap[50]); // Shift_L
    try T.expectEqual(xkb.mod.shift, x.modmap[62]); // Shift_R
    try T.expectEqual(xkb.mod.lock, x.modmap[66]); // Caps_Lock
    try T.expectEqual(xkb.mod.control, x.modmap[37]); // Control_L
    try T.expectEqual(xkb.mod.control, x.modmap[105]); // Control_R
    try T.expectEqual(xkb.mod.mod1, x.modmap[64]); // Alt_L
    try T.expectEqual(xkb.mod.mod4, x.modmap[133]); // Super_L
    try T.expectEqual(@as(u8, 0), x.modmap[38]); // a

    // The map is read again on request, and follows a changed keyboard.
    try rig.setxkbmap(&.{ "-option", "ctrl:nocaps" });
    try x.refresh(&conn);
    try T.expectEqual(xkb.mod.control, x.modmap[66]);
}

test "a server without the extension is MissingExtension" {
    const rig = try rig_.Rig.start();
    defer rig.stop();
    var conn = try x11.Conn.connect(T.allocator, .{ .display = rig.srv.display(), .authority_file = "/nonexistent/Xauthority" });
    defer conn.deinit();
    try T.expectError(error.MissingExtension, xkb.Xkb.initNamed(&conn, "NO-SUCH-EXTENSION"));
}
