//! The part of the X keyboard extension (XKB) the key events need: detectable auto-repeat, so a held key repeats as presses with no
//! releases between, and the keymap's modifier map, which says what modifier bits a key itself carries, so `mods` can be the state
//! after the event (the server reports the state from before it). Text from the keymap is another slice. See
//! `docs/design/linux-window.md`, "Keys".
const std = @import("std");
const Writer = std.Io.Writer;
const x11 = @import("x11.zig");
const input = @import("../input.zig");

/// What `Xkb.init` can fail with.
pub const InitError = x11.Error || error{
    /// The server has no XKEYBOARD extension (or not a version this client speaks).
    MissingExtension,
};

/// Modifier bits of a key event's `state` (core protocol: Shift, Lock, Control, Mod1 to Mod5 in bits 0 to 7).
pub const mod = struct {
    pub const shift: u8 = 0x01;
    pub const lock: u8 = 0x02;
    pub const control: u8 = 0x04;
    pub const mod1: u8 = 0x08;
    pub const mod4: u8 = 0x40;
};

/// `XkbPerClientFlags` bit: auto-repeat sends presses without the releases in between.
const pcf_detectable_auto_repeat: u32 = 1;
/// `XkbNewKeyboardNotify` and `XkbMapNotify`, bits of `SelectEvents`' `affectWhich`, and the `xkbType` of those events.
const new_keyboard_notify: u8 = 0;
const map_notify: u8 = 1;
/// `XkbModifierMapMask`, a bit of `GetMap`'s `partial`.
const map_modifier_map: u16 = 1 << 2;
/// The core keyboard device, for the `deviceSpec` of every XKB request.
const use_core_kbd: u16 = 0x100;
const first_keycode: u8 = 8;
const last_keycode: u8 = 255;

fn pad4(n: usize) usize {
    return (4 - n % 4) % 4;
}

/// Encodes `QueryExtension` (core opcode 98).
pub fn encodeQueryExtension(w: *Writer, name: []const u8) x11.EncodeError!void {
    const words = 2 + (name.len + pad4(name.len)) / 4;
    if (words > 0xFFFF) return error.RequestTooLong;
    try w.writeAll(&.{ 98, 0 });
    try w.writeInt(u16, @intCast(words), .little);
    try w.writeInt(u16, @intCast(name.len), .little);
    try w.writeInt(u16, 0, .little);
    try w.writeAll(name);
    try w.splatByteAll(0, pad4(name.len));
}

/// Encodes `XkbUseExtension`: the client speaks version 1.0.
pub fn encodeUseExtension(w: *Writer, opcode: u8) x11.EncodeError!void {
    try w.writeAll(&.{ opcode, 0, 2, 0 });
    try w.writeInt(u16, 1, .little);
    try w.writeInt(u16, 0, .little);
}

/// Encodes `XkbPerClientFlags` asking for detectable auto-repeat on the core keyboard.
pub fn encodePerClientFlags(w: *Writer, opcode: u8) x11.EncodeError!void {
    try w.writeAll(&.{ opcode, 21, 7, 0 });
    try w.writeInt(u16, use_core_kbd, .little);
    try w.writeInt(u16, 0, .little);
    try w.writeInt(u32, pcf_detectable_auto_repeat, .little); // change
    try w.writeInt(u32, pcf_detectable_auto_repeat, .little); // value
    try w.splatByteAll(0, 12); // controls to change, auto-reset controls and their values: none
}

/// Encodes `XkbSelectEvents` for `NewKeyboardNotify` and `MapNotify`, in every detail. Without them an XKB-aware client is not told
/// the keyboard changed (it is not sent the core `MappingNotify` either).
pub fn encodeSelectEvents(w: *Writer, opcode: u8) x11.EncodeError!void {
    const both: u16 = (1 << new_keyboard_notify) | (1 << map_notify);
    try w.writeAll(&.{ opcode, 1, 4, 0 });
    try w.writeInt(u16, use_core_kbd, .little);
    try w.writeInt(u16, both, .little); // affect which
    try w.writeInt(u16, 0, .little); // clear
    try w.writeInt(u16, both, .little); // select all
    try w.splatByteAll(0, 4); // map components: the all-details selection covers them
}

/// Encodes `XkbGetMap` asking for the modifier map of every keycode and nothing else.
pub fn encodeGetModifierMap(w: *Writer, opcode: u8) x11.EncodeError!void {
    try w.writeAll(&.{ opcode, 8, 7, 0 });
    try w.writeInt(u16, use_core_kbd, .little);
    try w.writeInt(u16, 0, .little); // full
    try w.writeInt(u16, map_modifier_map, .little); // partial
    try w.splatByteAll(0, 8); // types, symbols, actions and behaviours: none
    try w.writeInt(u16, 0, .little); // virtual modifiers
    try w.splatByteAll(0, 2); // explicit components: none
    try w.writeAll(&.{ first_keycode, last_keycode - first_keycode + 1 }); // modifier map keys
    try w.splatByteAll(0, 4); // virtual modifier map keys: none, then padding
}

/// Fills `out` from a `GetMap` reply that carries only the modifier map: the real modifier bits each keycode sets. Returns false
/// when the reply is not what `encodeGetModifierMap` asks for or is cut short.
pub fn parseModifierMap(reply: []const u8, out: *[256]u8) bool {
    if (reply.len < 40 or reply[0] != 1) return false;
    if (std.mem.readInt(u16, reply[12..14], .little) & map_modifier_map == 0) return false;
    const n: usize = reply[33];
    if (reply.len < 40 + n * 2) return false;
    out.* = @splat(0);
    for (0..n) |i| out[reply[40 + i * 2]] = reply[41 + i * 2];
    return true;
}

/// The modifiers in the core `state` bits: Shift, Control, Mod1 as `alt`, Mod4 as `super` and Lock as `caps`. Mod2 (Num Lock),
/// Mod3 and Mod5 (AltGr) set none of them.
pub fn modsFromBits(bits: u8) input.Mods {
    return .{
        .shift = bits & mod.shift != 0,
        .ctrl = bits & mod.control != 0,
        .alt = bits & mod.mod1 != 0,
        .super = bits & mod.mod4 != 0,
        .caps = bits & mod.lock != 0,
    };
}

/// The modifier bits after a key event. `bits` is the state before it, `carries` the bits the key sets in the modifier map and
/// `others` the bits the other keys still held carry. A press sets what the key carries; a release clears it unless another held
/// key carries it too, and leaves a lock (`Xkb.keyEvent` says when a release unlocks).
pub fn bitsAfter(bits: u8, carries: u8, press: bool, others: u8) u8 {
    if (press) return bits | carries;
    return bits & ~(carries & ~mod.lock & ~others);
}

/// What a key event came to once the keymap's modifiers are applied.
pub const KeyResult = struct {
    /// The key is already down: an auto-repeat.
    repeat: bool,
    /// The modifiers after the event.
    mods: input.Mods,
};

/// A connection's XKB state: whether the server repeats detectably, the modifier map, and which keycodes are down.
pub const Xkb = struct {
    opcode: u8,
    /// The code of this extension's events.
    first_event: u8,
    /// Detectable auto-repeat is on for this connection.
    detectable: bool,
    /// Per keycode, the real modifier bits it sets.
    modmap: [256]u8 = @splat(0),
    /// Keycodes down, one bit each.
    held: [32]u8 = @splat(0),
    /// The modifier bits after the last key event.
    bits: u8 = 0,
    /// Lock bits whose key was pressed while they were set: its release unlocks them (what XKB's `LockMods` does, so Caps Lock turns
    /// on at its press and off at its release).
    unlock: u8 = 0,

    /// Finds the extension, turns on detectable auto-repeat and reads the modifier map. Round trips.
    pub fn init(conn: *x11.Conn) InitError!Xkb {
        return initNamed(conn, "XKEYBOARD");
    }

    /// `init` with the extension's name given: a name no server has is how the missing-extension path is tested.
    pub fn initNamed(conn: *x11.Conn, name: []const u8) InitError!Xkb {
        const q = try conn.awaitReply(try conn.request(encodeQueryExtension, .{name}));
        defer q.deinit();
        if (q.bytes[8] == 0) return error.MissingExtension;
        const opcode = q.bytes[9];
        const u = try conn.awaitReply(try conn.request(encodeUseExtension, .{opcode}));
        defer u.deinit();
        if (u.data() == 0) return error.MissingExtension;
        const f = try conn.awaitReply(try conn.request(encodePerClientFlags, .{opcode}));
        defer f.deinit();
        _ = try conn.request(encodeSelectEvents, .{opcode});
        var self: Xkb = .{ .opcode = opcode, .first_event = q.bytes[10], .detectable = f.u32At(12) & pcf_detectable_auto_repeat != 0 };
        try self.refresh(conn);
        return self;
    }

    /// Reads the modifier map again, after the server said the keyboard mapping changed.
    pub fn refresh(self: *Xkb, conn: *x11.Conn) x11.Error!void {
        const r = try conn.awaitReply(try conn.request(encodeGetModifierMap, .{self.opcode}));
        defer r.deinit();
        if (!parseModifierMap(r.bytes, &self.modmap)) return error.ProtocolError;
    }

    /// Whether an extension event is one that says the keyboard changed, so `refresh` is due.
    pub fn isKeyboardChange(self: *const Xkb, code: u8, kind: u8) bool {
        return code == self.first_event and (kind == new_keyboard_notify or kind == map_notify);
    }

    fn isHeld(self: *const Xkb, keycode: u8) bool {
        return self.held[keycode >> 3] & (@as(u8, 1) << @intCast(keycode & 7)) != 0;
    }

    fn setHeld(self: *Xkb, keycode: u8, down: bool) void {
        const bit = @as(u8, 1) << @intCast(keycode & 7);
        if (down) self.held[keycode >> 3] |= bit else self.held[keycode >> 3] &= ~bit;
    }

    /// The modifier bits the held keys other than `keycode` carry.
    fn heldBits(self: *const Xkb, keycode: u8) u8 {
        var bits: u8 = 0;
        for (self.held, 0..) |byte, i| {
            if (byte == 0) continue;
            for (0..8) |b| {
                const code: u8 = @intCast(i * 8 + b);
                if (byte & (@as(u8, 1) << @intCast(b)) != 0 and code != keycode) bits |= self.modmap[code];
            }
        }
        return bits;
    }

    /// Applies one key event. `state` is the event's, from before it; a release the client makes up (focus was lost) passes the
    /// state this returned last, `self.bits`.
    pub fn keyEvent(self: *Xkb, keycode: u8, press: bool, state: u16) KeyResult {
        const repeat = press and self.isHeld(keycode);
        const carries = self.modmap[keycode];
        const before: u8 = @truncate(state);
        self.bits = bitsAfter(before, carries, press, self.heldBits(keycode));
        const locks = carries & mod.lock;
        if (press and !repeat and before & locks != 0) self.unlock |= locks;
        if (!press and self.unlock & locks != 0) {
            self.bits &= ~locks;
            self.unlock &= ~locks;
        }
        self.setHeld(keycode, press);
        return .{ .repeat = repeat, .mods = modsFromBits(self.bits) };
    }

    /// Forgets every held key (focus was lost, after their releases were made up).
    pub fn releaseAll(self: *Xkb) void {
        self.held = @splat(0);
    }
};
