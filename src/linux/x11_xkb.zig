//! The part of the X keyboard extension (XKB) the key events need: detectable auto-repeat, so a held key repeats as presses with no
//! releases between, the keymap's modifier map, which says what modifier bits a key itself carries, so `mods` can be the state
//! after the event (the server reports the state from before it), and the keymap's key types and symbols, from which the keysym
//! of a key under a group and a modifier state is read (`Keymap.symbol`). See `docs/design/linux-window.md`, "Keys" and
//! "Keymaps and text".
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
/// Bits of `GetMap`'s `full` and of its reply's `present`: the key types, the key symbols and the modifier map.
const map_key_types: u16 = 1 << 0;
const map_key_syms: u16 = 1 << 1;
const map_modifier_map: u16 = 1 << 2;
const map_wanted = map_key_types | map_key_syms | map_modifier_map;
/// The core keyboard device, for the `deviceSpec` of every XKB request.
const use_core_kbd: u16 = 0x100;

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

/// Encodes `XkbGetMap` asking for the key types, the key symbols and the modifier map of every keycode, and nothing else.
pub fn encodeGetMap(w: *Writer, opcode: u8) x11.EncodeError!void {
    try w.writeAll(&.{ opcode, 8, 7, 0 });
    try w.writeInt(u16, use_core_kbd, .little);
    try w.writeInt(u16, map_wanted, .little); // full
    try w.writeInt(u16, 0, .little); // partial
    try w.splatByteAll(0, 8); // type, symbol, action and behaviour ranges: the full components need none
    try w.writeInt(u16, 0, .little); // virtual modifiers
    try w.splatByteAll(0, 8); // explicit components, modifier map and virtual modifier map ranges, padding
}

/// One key type: which modifiers it looks at and where its map entries are (`Keymap.entries`).
pub const KeyType = struct {
    /// The modifier bits (real, with virtual modifiers already bound by the server) that choose a level.
    mask: u8,
    first: u32,
    count: u32,
};

/// One entry of a key type's map: the modifier state `mods` (already masked) gives `level`.
pub const MapEntry = struct { mods: u8, level: u8 };

/// What the keymap says about one keycode: its key type per group, and its keysyms group after group, `width` levels each.
pub const KeySyms = struct {
    types: [4]u8 = @splat(0),
    /// The low four bits are the number of groups; `0x40` clamps a group out of range into range, `0x80` redirects it to
    /// the group in bits 4 and 5, and neither wraps it around.
    group_info: u8 = 0,
    width: u8 = 0,
    first: u32 = 0,
};

/// The keymap's key types and symbols, so the keysym of any key under any group and modifier state can be looked up without
/// asking the server again. Replaced as a whole when the keyboard changes.
pub const Keymap = struct {
    types: []KeyType = &.{},
    entries: []MapEntry = &.{},
    keys: [256]KeySyms = @splat(.{}),
    syms: []u32 = &.{},

    /// Frees the keymap and leaves it empty (every key has no keysym).
    pub fn deinit(self: *Keymap, alloc: std.mem.Allocator) void {
        alloc.free(self.types);
        alloc.free(self.entries);
        alloc.free(self.syms);
        self.* = .{};
    }

    /// The keysym `keycode` gives under a key event's `state` (modifier bits 0 to 7, group in bits 13 and 14); 0 (`NoSymbol`)
    /// when it has none there.
    pub fn symbol(self: *const Keymap, keycode: u8, state: u16) u32 {
        const k = self.keys[keycode];
        const groups: u8 = k.group_info & 0x0f;
        if (groups == 0) return 0;
        var group: u8 = @intCast((state >> 13) & 3);
        if (group >= groups) {
            if (k.group_info & 0x40 != 0) {
                group = groups - 1;
            } else if (k.group_info & 0x80 != 0) {
                group = (k.group_info >> 4) & 3;
                if (group >= groups) return 0;
            } else {
                group %= groups;
            }
        }
        const type_index = k.types[group];
        if (type_index >= self.types.len) return 0;
        const ty = self.types[type_index];
        const held: u8 = @as(u8, @truncate(state)) & ty.mask;
        var level: u8 = 0;
        for (self.entries[ty.first..][0..ty.count]) |e| {
            if (e.mods == held) level = e.level;
        }
        if (level >= k.width) return 0;
        return self.syms[k.first + @as(u32, group) * k.width + level];
    }
};

const Cursor = struct {
    bytes: []const u8,
    at: usize,

    fn take(self: *Cursor, n: usize) ?[]const u8 {
        if (self.bytes.len - self.at < n) return null;
        defer self.at += n;
        return self.bytes[self.at..][0..n];
    }
};

/// What parsing a `GetMap` reply can fail with.
pub const ParseError = error{ BadReply, OutOfMemory };

/// Fills `keymap` and `modmap` (the real modifier bits each keycode sets) from a `GetMap` reply to `encodeGetMap`; both are left
/// as they were on an error. `BadReply` for a reply that is not what `encodeGetMap` asks for or is cut short.
pub fn parseMap(alloc: std.mem.Allocator, reply: []const u8, keymap: *Keymap, modmap: *[256]u8) ParseError!void {
    if (reply.len < 40 or reply[0] != 1) return error.BadReply;
    if (std.mem.readInt(u16, reply[12..14], .little) & map_wanted != map_wanted) return error.BadReply;
    const n_types: usize = reply[15];
    const first_sym: usize = reply[17];
    const n_syms: usize = reply[20];
    const n_modmap: usize = reply[33];
    var cur: Cursor = .{ .bytes = reply, .at = 40 };

    var types: std.ArrayList(KeyType) = .empty;
    defer types.deinit(alloc);
    var entries: std.ArrayList(MapEntry) = .empty;
    defer entries.deinit(alloc);
    for (0..n_types) |_| {
        const h = cur.take(8) orelse return error.BadReply;
        const n_entries: usize = h[5];
        const first: u32 = @intCast(entries.items.len);
        const raw = cur.take(n_entries * 8) orelse return error.BadReply;
        for (0..n_entries) |i| {
            const e = raw[i * 8 ..][0..8];
            if (e[0] != 0) try entries.append(alloc, .{ .mods = e[1], .level = e[2] });
        }
        if (h[6] != 0) _ = cur.take(n_entries * 4) orelse return error.BadReply; // preserved modifiers: not needed
        try types.append(alloc, .{ .mask = h[0], .first = first, .count = @as(u32, @intCast(entries.items.len)) - first });
    }

    var keys: [256]KeySyms = @splat(.{});
    var syms: std.ArrayList(u32) = .empty;
    defer syms.deinit(alloc);
    for (0..n_syms) |i| {
        const h = cur.take(8) orelse return error.BadReply;
        const n: usize = std.mem.readInt(u16, h[6..8], .little);
        const raw = cur.take(n * 4) orelse return error.BadReply;
        const code = first_sym + i;
        if (code > 255) return error.BadReply;
        const width: usize = h[5];
        const groups: usize = h[4] & 0x0f;
        if (groups * width != n) return error.BadReply;
        keys[code] = .{ .types = h[0..4].*, .group_info = h[4], .width = h[5], .first = @intCast(syms.items.len) };
        for (0..n) |j| try syms.append(alloc, std.mem.readInt(u32, raw[j * 4 ..][0..4], .little));
    }

    var mods: [256]u8 = @splat(0);
    const pairs = cur.take(n_modmap * 2) orelse return error.BadReply;
    for (0..n_modmap) |i| mods[pairs[i * 2]] = pairs[i * 2 + 1];

    const new_types = try types.toOwnedSlice(alloc);
    errdefer alloc.free(new_types);
    const new_entries = try entries.toOwnedSlice(alloc);
    errdefer alloc.free(new_entries);
    const new_syms = try syms.toOwnedSlice(alloc);
    keymap.deinit(alloc);
    keymap.* = .{ .types = new_types, .entries = new_entries, .keys = keys, .syms = new_syms };
    modmap.* = mods;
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
    /// The key types and symbols: what each key types under each group and modifier state.
    keymap: Keymap = .{},
    /// Keycodes down, one bit each.
    held: [32]u8 = @splat(0),
    /// The modifier bits after the last key event.
    bits: u8 = 0,
    /// Lock bits whose key was pressed while they were set: its release unlocks them (what XKB's `LockMods` does, so Caps Lock turns
    /// on at its press and off at its release).
    unlock: u8 = 0,

    /// Finds the extension, turns on detectable auto-repeat and reads the keymap. Round trips.
    pub fn init(conn: *x11.Conn) InitError!Xkb {
        return initNamed(conn, "XKEYBOARD");
    }

    /// `init` with the extension's name given: a name no server has is how the missing-extension path is tested.
    pub fn initNamed(conn: *x11.Conn, name: []const u8) InitError!Xkb {
        const ext = (try conn.queryExtension(name)) orelse return error.MissingExtension;
        const opcode = ext.major_opcode;
        const u = try conn.awaitReply(try conn.request(encodeUseExtension, .{opcode}));
        defer u.deinit();
        if (u.data() == 0) return error.MissingExtension;
        const f = try conn.awaitReply(try conn.request(encodePerClientFlags, .{opcode}));
        defer f.deinit();
        _ = try conn.request(encodeSelectEvents, .{opcode});
        var self: Xkb = .{ .opcode = opcode, .first_event = ext.first_event, .detectable = f.u32At(12) & pcf_detectable_auto_repeat != 0 };
        try self.refresh(conn);
        return self;
    }

    /// Reads the keymap and the modifier map again, after the server said the keyboard mapping changed.
    pub fn refresh(self: *Xkb, conn: *x11.Conn) x11.Error!void {
        const r = try conn.awaitReply(try conn.request(encodeGetMap, .{self.opcode}));
        defer r.deinit();
        parseMap(conn.alloc, r.bytes, &self.keymap, &self.modmap) catch |e| return switch (e) {
            error.OutOfMemory => error.OutOfMemory,
            error.BadReply => error.ProtocolError,
        };
    }

    /// Frees the keymap. `alloc` is the connection's.
    pub fn deinit(self: *Xkb, alloc: std.mem.Allocator) void {
        self.keymap.deinit(alloc);
    }

    /// The keysym `keycode` gives under a key event's `state`; 0 when it has none.
    pub fn symbol(self: *const Xkb, keycode: u8, state: u16) u32 {
        return self.keymap.symbol(keycode, state);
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
