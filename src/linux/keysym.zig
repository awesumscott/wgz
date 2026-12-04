//! X11 keysyms: the character a keysym stands for, a keysym's name (for Compose files), and the keysym classes the text path
//! needs. Backend-neutral: the X11 backend gets keysyms from `XkbGetMap` and the Wayland one from its keymap file, and both
//! read them through here. The table is `keysym_table.zig`, generated from `keysymdef.h` (`zig build gen-keysym`).
const std = @import("std");
const table = @import("keysym_table.zig");

/// The `Multi_key` keysym, the Compose key.
pub const multi_key: u32 = 0xff20;

/// The Unicode codepoint a keysym stands for, or 0 when it stands for none (a function key, a modifier, a dead key). The
/// control keys that `keysymdef.h` gives a codepoint (BackSpace, Tab, Return, Escape, Delete) return their control code, which
/// is what `input.isTextCodepoint` rejects; a Unicode keysym (`0x01000000` plus the codepoint) is that codepoint.
pub fn toCodepoint(sym: u32) u21 {
    if (sym >= 0x01000100 and sym <= 0x0110ffff) {
        const cp = sym - 0x01000000;
        return if (cp >= 0xD800 and cp <= 0xDFFF) 0 else @intCast(cp);
    }
    var lo: usize = 0;
    var hi: usize = table.codepoints.len;
    while (lo < hi) {
        const mid = lo + (hi - lo) / 2;
        const m = table.codepoints[mid];
        if (m.sym == sym) return m.cp;
        if (m.sym < sym) lo = mid + 1 else hi = mid;
    }
    return 0;
}

/// A dead key: it types nothing itself and changes what a Compose sequence, or the next key, gives.
pub fn isDead(sym: u32) bool {
    return sym >= 0xfe50 and sym <= 0xfe8f;
}

/// A modifier or lock key (Shift, Control, Alt, Super, Hyper, Caps Lock, the ISO level and group shifts, Mode_switch, Num_Lock):
/// pressing one does not take part in a Compose sequence.
pub fn isModifier(sym: u32) bool {
    return (sym >= 0xffe1 and sym <= 0xffee) or (sym >= 0xfe01 and sym <= 0xfe13) or sym == 0xff7e or sym == 0xff7f;
}

/// The keysym named `name` as a Compose file spells it: a name from `keysymdef.h` without `XK_`, `U` and 4 to 8 hex digits for a
/// Unicode character, or `0x` and hex digits for the raw value. Null for anything else.
pub fn fromName(name: []const u8) ?u32 {
    if (name.len == 0) return null;
    var lo: usize = 0;
    var hi: usize = table.names.len;
    while (lo < hi) {
        const mid = lo + (hi - lo) / 2;
        const m = table.names[mid];
        switch (std.mem.order(u8, m.name, name)) {
            .eq => return m.sym,
            .lt => lo = mid + 1,
            .gt => hi = mid,
        }
    }
    if (name[0] == 'U' and name.len >= 5 and name.len <= 9) {
        const cp = std.fmt.parseInt(u32, name[1..], 16) catch return null;
        if (cp < 0x20 or (cp > 0x7e and cp < 0xa0) or cp > 0x10ffff) return null;
        return if (cp < 0x100) cp else 0x01000000 + cp;
    }
    if (std.mem.startsWith(u8, name, "0x") and name.len > 2) return std.fmt.parseInt(u32, name[2..], 16) catch null;
    return null;
}

const T = std.testing;

test "the table is sorted, so the lookups can search it" {
    for (table.codepoints[1..], 0..) |m, i| try T.expect(table.codepoints[i].sym < m.sym);
    for (table.names[1..], 0..) |n, i| try T.expect(std.mem.lessThan(u8, table.names[i].name, n.name));
}

test "Latin-1, legacy and Unicode keysyms give their character" {
    try T.expectEqual(@as(u21, 'a'), toCodepoint('a'));
    try T.expectEqual(@as(u21, ' '), toCodepoint(0x20));
    try T.expectEqual(@as(u21, 0xE9), toCodepoint(0xE9)); // eacute
    try T.expectEqual(@as(u21, 0xFF), toCodepoint(0xFF));
    try T.expectEqual(@as(u21, 0x20AC), toCodepoint(0x20ac)); // EuroSign
    try T.expectEqual(@as(u21, 0x0104), toCodepoint(0x01a1)); // Aogonek
    try T.expectEqual(@as(u21, 0x0430), toCodepoint(0x06c1)); // Cyrillic_a
    try T.expectEqual(@as(u21, 0x1F600), toCodepoint(0x0101F600));
    try T.expectEqual(@as(u21, 0x10FFFF), toCodepoint(0x0110ffff));
    try T.expectEqual(@as(u21, 0), toCodepoint(0x0111_0000)); // beyond Unicode
    try T.expectEqual(@as(u21, 0), toCodepoint(0x0100D800)); // a surrogate
    try T.expectEqual(@as(u21, 0), toCodepoint(0x0100DFFF));
}

test "the keypad keysyms are the characters on their keys, and the control keys their control codes" {
    try T.expectEqual(@as(u21, ' '), toCodepoint(0xff80)); // KP_Space
    try T.expectEqual(@as(u21, '*'), toCodepoint(0xffaa)); // KP_Multiply
    try T.expectEqual(@as(u21, '+'), toCodepoint(0xffab)); // KP_Add
    try T.expectEqual(@as(u21, ','), toCodepoint(0xffac)); // KP_Separator
    try T.expectEqual(@as(u21, '.'), toCodepoint(0xffae)); // KP_Decimal
    try T.expectEqual(@as(u21, '/'), toCodepoint(0xffaf)); // KP_Divide
    try T.expectEqual(@as(u21, '0'), toCodepoint(0xffb0)); // KP_0
    try T.expectEqual(@as(u21, '9'), toCodepoint(0xffb9)); // KP_9
    try T.expectEqual(@as(u21, '='), toCodepoint(0xffbd)); // KP_Equal
    try T.expectEqual(@as(u21, 0x08), toCodepoint(0xff08)); // BackSpace
    try T.expectEqual(@as(u21, 0x0D), toCodepoint(0xff0d)); // Return
    try T.expectEqual(@as(u21, 0x1B), toCodepoint(0xff1b)); // Escape
    try T.expectEqual(@as(u21, 0x7F), toCodepoint(0xffff)); // Delete
}

test "keysyms with no character give 0" {
    try T.expectEqual(@as(u21, 0), toCodepoint(0)); // NoSymbol
    try T.expectEqual(@as(u21, 0), toCodepoint(0xffe1)); // Shift_L
    try T.expectEqual(@as(u21, 0), toCodepoint(0xff51)); // Left
    try T.expectEqual(@as(u21, 0), toCodepoint(0xffbe)); // F1
    try T.expectEqual(@as(u21, 0), toCodepoint(0xfe51)); // dead_acute
    try T.expectEqual(@as(u21, 0), toCodepoint(0xffffff)); // VoidSymbol
}

test "dead keys and modifiers are classed" {
    try T.expect(isDead(0xfe50) and isDead(0xfe51) and isDead(0xfe8d));
    try T.expect(!isDead(0xfe4f) and !isDead(0xfe90) and !isDead('a'));
    for ([_]u32{ 0xffe1, 0xffe9, 0xffee, 0xfe01, 0xfe03, 0xfe13, 0xff7e, 0xff7f }) |s| try T.expect(isModifier(s));
    for ([_]u32{ 0xffe0, 0xffef, 0xfe00, 0xfe14, 0xff7d, 'a', 0xff20 }) |s| try T.expect(!isModifier(s));
}

test "names resolve as a Compose file spells them" {
    try T.expectEqual(@as(?u32, 0x20), fromName("space"));
    try T.expectEqual(@as(?u32, 'a'), fromName("a"));
    try T.expectEqual(@as(?u32, 'A'), fromName("A"));
    try T.expectEqual(@as(?u32, 0xE9), fromName("eacute"));
    try T.expectEqual(@as(?u32, multi_key), fromName("Multi_key"));
    try T.expectEqual(@as(?u32, 0xfe51), fromName("dead_acute"));
    try T.expectEqual(@as(?u32, 0x20ac), fromName("EuroSign"));
    try T.expectEqual(@as(?u32, 0x0100_2284), fromName("U2284"));
    try T.expectEqual(@as(?u32, 0x01_01F600), fromName("U1F600"));
    try T.expectEqual(@as(?u32, 0xE9), fromName("U00E9")); // Latin-1 stays a Latin-1 keysym
    try T.expectEqual(@as(?u32, 0x1234), fromName("0x1234"));
    try T.expectEqual(@as(?u32, 0xff20), fromName("0xff20"));
}

test "names that are not keysyms are null" {
    try T.expectEqual(@as(?u32, null), fromName(""));
    try T.expectEqual(@as(?u32, null), fromName("NoSuchKeysym"));
    try T.expectEqual(@as(?u32, null), fromName("U12")); // too few digits
    try T.expectEqual(@as(?u32, null), fromName("U110000")); // beyond Unicode
    try T.expectEqual(@as(?u32, null), fromName("U0085")); // a control character
    try T.expectEqual(@as(?u32, null), fromName("U00zz"));
    try T.expectEqual(@as(?u32, null), fromName("U0000000001")); // too long
    try T.expectEqual(@as(?u32, null), fromName("0x"));
    try T.expectEqual(@as(?u32, null), fromName("0xzz"));
    try T.expectEqual(@as(?u32, null), fromName("Zzz"));
    try T.expectEqual(@as(?u32, null), fromName("aaaa")); // sorts inside the table, is not in it
}
