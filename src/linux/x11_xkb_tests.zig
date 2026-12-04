//! Tests of `x11_xkb.zig`: the encoders and the modifier arithmetic on bytes, the extension against an Xvfb of the test's own.
const std = @import("std");
const input = @import("../input.zig");
const x11 = @import("x11.zig");
const xkb = @import("x11_xkb.zig");
const rig_ = @import("xtest_rig.zig");
const T = std.testing;

fn encoded(comptime enc: anytype, args: anytype) ![]u8 {
    var out: std.Io.Writer.Allocating = .init(T.allocator);
    errdefer out.deinit();
    try @call(.auto, enc, .{&out.writer} ++ args);
    return out.toOwnedSlice();
}

test "the requests encode to their wire form" {
    const u = try encoded(xkb.encodeUseExtension, .{@as(u8, 135)});
    defer T.allocator.free(u);
    try T.expectEqualSlices(u8, &.{ 135, 0, 2, 0, 1, 0, 0, 0 }, u);

    const f = try encoded(xkb.encodePerClientFlags, .{@as(u8, 135)});
    defer T.allocator.free(f);
    try T.expectEqual(@as(usize, 28), f.len);
    try T.expectEqualSlices(u8, &.{ 135, 21, 7, 0, 0, 1, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0 }, f[0..16]);
    try T.expectEqualSlices(u8, &(@as([12]u8, @splat(0))), f[16..]);

    const g = try encoded(xkb.encodeGetMap, .{@as(u8, 135)});
    defer T.allocator.free(g);
    try T.expectEqual(@as(usize, 28), g.len);
    try T.expectEqualSlices(u8, &.{ 135, 8, 7, 0, 0, 1, 7, 0, 0, 0 }, g[0..10]); // full: types, symbols, modifier map
    try T.expectEqualSlices(u8, &(@as([18]u8, @splat(0))), g[10..]);

    const s = try encoded(xkb.encodeSelectEvents, .{@as(u8, 135)});
    defer T.allocator.free(s);
    try T.expectEqualSlices(u8, &.{ 135, 1, 4, 0, 0, 1, 3, 0, 0, 0, 3, 0, 0, 0, 0, 0 }, s);
}

const Bytes = std.ArrayList(u8);

/// A `GetMap` reply in the wire form the server sends, for a small keymap: four key types and ten keys.
///
/// Types: 0 one level; 1 two levels on Shift; 2 alphabetic (Shift or Lock gives level 1, with a preserve list and an inactive
/// entry); 3 four levels on Shift and Mod5. Keys from 38: `a` in group 1 and `q` in group 2 (alphabetic); `e` with Euro on
/// Mod5; one with no symbols; two groups that clamp; two that redirect (to group 1, to a group that does not exist); two that
/// wrap; one with a type that does not exist; one whose level is beyond its width; one more with two levels.
fn fixtureReply(alloc: std.mem.Allocator) ![]u8 {
    var b: Bytes = .empty;
    errdefer b.deinit(alloc);
    var head: [40]u8 = @splat(0);
    head[0] = 1;
    std.mem.writeInt(u16, head[12..14], 7, .little);
    head[15] = 4; // types
    head[17] = 38; // first key
    head[20] = 10; // keys
    head[33] = 2; // modifier map pairs
    try b.appendSlice(alloc, &head);
    // Types: mask, real mods, vmods (2), levels, entries, preserve, pad; then 8 bytes an entry: active, mask, level, mods, vmods (2), pad (2).
    try b.appendSlice(alloc, &.{ 0, 0, 0, 0, 1, 0, 0, 0 });
    try b.appendSlice(alloc, &.{ 1, 1, 0, 0, 2, 1, 0, 0, 1, 1, 1, 1, 0, 0, 0, 0 });
    try b.appendSlice(alloc, &.{ 3, 3, 0, 0, 2, 3, 1, 0 });
    try b.appendSlice(alloc, &.{ 1, 1, 1, 1, 0, 0, 0, 0, 1, 2, 1, 2, 0, 0, 0, 0, 0, 3, 5, 3, 0, 0, 0, 0 });
    try b.appendSlice(alloc, &.{ 0, 0, 0, 0, 1, 1, 0, 0, 0, 0, 0, 0 }); // preserve: 3 entries of mask, real, vmods
    try b.appendSlice(alloc, &.{ 0x81, 0x81, 0, 0, 4, 3, 0, 0 });
    try b.appendSlice(alloc, &.{ 1, 1, 1, 1, 0, 0, 0, 0, 1, 0x80, 2, 0x80, 0, 0, 0, 0, 1, 0x81, 3, 0x81, 0, 0, 0, 0 });
    const keys = [_]struct { types: [4]u8, info: u8, width: u8, syms: []const u32 }{
        .{ .types = .{ 2, 2, 0, 0 }, .info = 2, .width = 2, .syms = &.{ 'a', 'A', 'q', 'Q' } },
        .{ .types = .{ 3, 0, 0, 0 }, .info = 1, .width = 4, .syms = &.{ 'e', 'E', 0x20ac, 0xa2 } },
        .{ .types = .{ 0, 0, 0, 0 }, .info = 0, .width = 0, .syms = &.{} },
        .{ .types = .{ 0, 0, 0, 0 }, .info = 0x42, .width = 1, .syms = &.{ 'x', 'y' } },
        .{ .types = .{ 0, 0, 0, 0 }, .info = 0x92, .width = 1, .syms = &.{ 'r', 's' } },
        .{ .types = .{ 0, 0, 0, 0 }, .info = 0xb2, .width = 1, .syms = &.{ 't', 'u' } },
        .{ .types = .{ 0, 0, 0, 0 }, .info = 0x03, .width = 1, .syms = &.{ 'v', 'w', 'z' } },
        .{ .types = .{ 9, 0, 0, 0 }, .info = 1, .width = 1, .syms = &.{'b'} },
        .{ .types = .{ 3, 0, 0, 0 }, .info = 1, .width = 1, .syms = &.{'c'} },
        .{ .types = .{ 1, 0, 0, 0 }, .info = 1, .width = 2, .syms = &.{ 'd', 'D' } },
    };
    for (keys) |k| {
        try b.appendSlice(alloc, &k.types);
        try b.appendSlice(alloc, &.{ k.info, k.width, @intCast(k.syms.len), 0 });
        for (k.syms) |s| try b.appendSlice(alloc, &std.mem.toBytes(std.mem.nativeToLittle(u32, s)));
    }
    try b.appendSlice(alloc, &.{ 50, 1, 66, 2 });
    return b.toOwnedSlice(alloc);
}

const shift: u16 = 1;
const lock: u16 = 2;
const mod5: u16 = 0x80;

fn group(g: u16) u16 {
    return g << 13;
}

test "a keymap reply gives the keysym of a key under each group and modifier state" {
    const reply = try fixtureReply(T.allocator);
    defer T.allocator.free(reply);
    var km: xkb.Keymap = .{};
    defer km.deinit(T.allocator);
    var mm: [256]u8 = @splat(0xFF);
    try xkb.parseMap(T.allocator, reply, &km, &mm);

    // Alphabetic: Shift or Lock raises the level, both together do not; other modifiers are not the type's business.
    try T.expectEqual(@as(u32, 'a'), km.symbol(38, 0));
    try T.expectEqual(@as(u32, 'A'), km.symbol(38, shift));
    try T.expectEqual(@as(u32, 'A'), km.symbol(38, lock));
    try T.expectEqual(@as(u32, 'a'), km.symbol(38, shift | lock));
    try T.expectEqual(@as(u32, 'a'), km.symbol(38, 0x04 | 0x10)); // Control and Mod2
    try T.expectEqual(@as(u32, 'q'), km.symbol(38, group(1)));
    try T.expectEqual(@as(u32, 'Q'), km.symbol(38, group(1) | shift));
    // A group the key does not have wraps around.
    try T.expectEqual(@as(u32, 'a'), km.symbol(38, group(2)));
    try T.expectEqual(@as(u32, 'q'), km.symbol(38, group(3)));
    // Four levels: Mod5 is the third.
    try T.expectEqual(@as(u32, 'e'), km.symbol(39, 0));
    try T.expectEqual(@as(u32, 'E'), km.symbol(39, shift));
    try T.expectEqual(@as(u32, 0x20ac), km.symbol(39, mod5));
    try T.expectEqual(@as(u32, 0xa2), km.symbol(39, mod5 | shift));
    try T.expectEqual(@as(u32, 'e'), km.symbol(39, 0x10));
    // No symbols, and a keycode the reply does not mention.
    try T.expectEqual(@as(u32, 0), km.symbol(40, 0));
    try T.expectEqual(@as(u32, 0), km.symbol(200, 0));
    // Clamp, redirect (to a group that exists, and to one that does not) and wrap.
    try T.expectEqual(@as(u32, 'x'), km.symbol(41, 0));
    try T.expectEqual(@as(u32, 'y'), km.symbol(41, group(1)));
    try T.expectEqual(@as(u32, 'y'), km.symbol(41, group(3)));
    try T.expectEqual(@as(u32, 's'), km.symbol(42, group(2)));
    try T.expectEqual(@as(u32, 0), km.symbol(43, group(2)));
    try T.expectEqual(@as(u32, 'v'), km.symbol(44, group(3)));
    try T.expectEqual(@as(u32, 'z'), km.symbol(44, group(2)));
    // A key type that is not there, and a level beyond the width.
    try T.expectEqual(@as(u32, 0), km.symbol(45, 0));
    try T.expectEqual(@as(u32, 'c'), km.symbol(46, 0));
    try T.expectEqual(@as(u32, 0), km.symbol(46, shift));
    // The inactive map entry of the alphabetic type did nothing, and the types' entries are the active ones.
    try T.expectEqual(@as(usize, 4), km.types.len);
    try T.expectEqual(@as(usize, 1 + 2 + 3), km.entries.len);
    // The modifier map came with it.
    try T.expectEqual(@as(u8, 1), mm[50]);
    try T.expectEqual(@as(u8, 2), mm[66]);
    try T.expectEqual(@as(u8, 0), mm[51]);
}

test "a keymap reply that is wrong or cut short is refused and leaves the old keymap" {
    const reply = try fixtureReply(T.allocator);
    defer T.allocator.free(reply);
    var km: xkb.Keymap = .{};
    defer km.deinit(T.allocator);
    var mm: [256]u8 = @splat(0xFF);
    try xkb.parseMap(T.allocator, reply, &km, &mm);

    for (0..reply.len) |n| try T.expectError(error.BadReply, xkb.parseMap(T.allocator, reply[0..n], &km, &mm));
    const copy = try T.allocator.dupe(u8, reply);
    defer T.allocator.free(copy);
    copy[0] = 0; // an error packet
    try T.expectError(error.BadReply, xkb.parseMap(T.allocator, copy, &km, &mm));
    copy[0] = 1;
    std.mem.writeInt(u16, copy[12..14], 3, .little); // no modifier map in it
    try T.expectError(error.BadReply, xkb.parseMap(T.allocator, copy, &km, &mm));
    std.mem.writeInt(u16, copy[12..14], 7, .little);
    copy[17] = 250; // ten keys from 250 run past keycode 255
    try T.expectError(error.BadReply, xkb.parseMap(T.allocator, copy, &km, &mm));
    copy[17] = 38;
    const keys_at = 40 + 8 + 16 + 8 + 24 + 12 + 8 + 24; // the first key's header
    copy[keys_at + 5] = 3; // width 3 of 2 groups is not the 4 symbols it carries
    try T.expectError(error.BadReply, xkb.parseMap(T.allocator, copy, &km, &mm));
    // The keymap that was there is untouched throughout.
    try T.expectEqual(@as(u32, 'a'), km.symbol(38, 0));
    try T.expectEqual(@as(u8, 2), mm[66]);
}

fn parseTwice(alloc: std.mem.Allocator, reply: []const u8) !void {
    var km: xkb.Keymap = .{};
    defer km.deinit(alloc);
    var mm: [256]u8 = undefined;
    try xkb.parseMap(alloc, reply, &km, &mm);
    try xkb.parseMap(alloc, reply, &km, &mm); // replaces the first
    try T.expectEqual(@as(u32, 'a'), km.symbol(38, 0));
}

test "parsing a keymap reply survives an allocation failing at any point" {
    const reply = try fixtureReply(T.allocator);
    defer T.allocator.free(reply);
    try T.checkAllAllocationFailures(T.allocator, parseTwice, .{reply});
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
    const rig = try rig_.Rig.start(.{});
    defer rig.stop();
    var conn = try x11.Conn.connect(T.allocator, .{ .display = rig.srv.display(), .authority_file = "/nonexistent/Xauthority" });
    defer conn.deinit();
    var x = try xkb.Xkb.init(&conn);
    defer x.deinit(T.allocator);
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

test "against a server: the keymap gives each layout's keysyms, and is read again when the layout changes" {
    const rig = try rig_.Rig.start(.{});
    defer rig.stop();
    var conn = try x11.Conn.connect(T.allocator, .{ .display = rig.srv.display(), .authority_file = "/nonexistent/Xauthority" });
    defer conn.deinit();
    var x = try xkb.Xkb.init(&conn);
    defer x.deinit(T.allocator);

    try rig.setxkbmap(&.{ "-layout", "us" });
    try x.refresh(&conn);
    try T.expectEqual(@as(u32, 'a'), x.symbol(38, 0));
    try T.expectEqual(@as(u32, 'A'), x.symbol(38, shift));
    try T.expectEqual(@as(u32, 'A'), x.symbol(38, lock));
    try T.expectEqual(@as(u32, 'a'), x.symbol(38, shift | lock));
    try T.expectEqual(@as(u32, '1'), x.symbol(10, 0));
    try T.expectEqual(@as(u32, '!'), x.symbol(10, shift));
    try T.expectEqual(@as(u32, 0xff0d), x.symbol(36, 0)); // Return
    try T.expectEqual(@as(u32, 0xffe1), x.symbol(50, 0)); // Shift_L
    try T.expectEqual(@as(u32, 0xff51), x.symbol(113, 0)); // Left

    try rig.setxkbmap(&.{ "-layout", "fr" });
    try x.refresh(&conn);
    try T.expectEqual(@as(u32, 'q'), x.symbol(38, 0));
    try T.expectEqual(@as(u32, '&'), x.symbol(10, 0));
    try T.expectEqual(@as(u32, '1'), x.symbol(10, shift));
    try T.expectEqual(@as(u32, 0xfe52), x.symbol(34, 0)); // dead_circumflex

    // AltGr is Mod5: the virtual modifier the key types name is bound, so the third level is reached.
    try rig.setxkbmap(&.{ "-layout", "de" });
    try x.refresh(&conn);
    try T.expectEqual(@as(u32, 'e'), x.symbol(26, 0));
    try T.expectEqual(@as(u32, 0x20ac), x.symbol(26, mod5));
    try T.expectEqual(@as(u32, '@'), x.symbol(24, mod5));
    try T.expectEqual(@as(u32, 'z'), x.symbol(29, 0));

    // Two groups: the second is chosen by the state's group bits.
    try rig.setxkbmap(&.{ "-layout", "us,ru", "-option", "grp:alt_shift_toggle" });
    try x.refresh(&conn);
    try T.expectEqual(@as(u32, 'a'), x.symbol(38, 0));
    try T.expectEqual(@as(u32, 0x06c6), x.symbol(38, group(1))); // Cyrillic_ef
}

test "a server without the extension is MissingExtension" {
    const rig = try rig_.Rig.start(.{});
    defer rig.stop();
    var conn = try x11.Conn.connect(T.allocator, .{ .display = rig.srv.display(), .authority_file = "/nonexistent/Xauthority" });
    defer conn.deinit();
    try T.expectError(error.MissingExtension, xkb.Xkb.initNamed(&conn, "NO-SUCH-EXTENSION"));
}
