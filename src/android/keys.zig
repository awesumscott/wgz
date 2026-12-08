//! Android keys (`docs/design/android.md`, "Input mapping"): an `AKeyEvent` as a plain record (`KeyRecord`, which the Android host
//! reads through the NDK's accessors, with the character `KeyCharacterMap` gives over JNI), and `Keyboard`, which turns records into
//! wgz's `input.KeyEvent`s and releases the keys still down when focus goes, as Win32 and X11 do.
//!
//! Pure: no NDK call, so it is tested on every host.
//!
//! - `key` is the physical key: the scan code is the Linux evdev code (Android reads the kernel's input devices), so it goes through
//!   the table X11 uses (`input.keyFromEvdev`). An event with no scan code wgz knows (an injected one, a key of the navigation bar)
//!   falls back to its `AKEYCODE_*` (`keyFromKeycode`).
//! - Back (`AKEYCODE_BACK`, evdev `KEY_BACK`) is `.browser_back`; the app decides whether to finish.
//! - `char` is `KeyCharacterMap.get(keyCode, charMeta(metaState))`: Control, Meta and a left Alt do not change it, as on Win32 and
//!   X11 (Ctrl+C is `c`), and a right Alt (Android's AltGr) does where the layout gives it a character.
const std = @import("std");
const input = @import("wgz_input");

/// The `AKEYCODE_*` values (`<android/keycodes.h>`) that name a wgz key.
pub const Keycode = enum(u16) {
    back = 4,
    @"0" = 7,
    @"1" = 8,
    @"2" = 9,
    @"3" = 10,
    @"4" = 11,
    @"5" = 12,
    @"6" = 13,
    @"7" = 14,
    @"8" = 15,
    @"9" = 16,
    dpad_up = 19,
    dpad_down = 20,
    dpad_left = 21,
    dpad_right = 22,
    a = 29,
    b = 30,
    c = 31,
    d = 32,
    e = 33,
    f = 34,
    g = 35,
    h = 36,
    i = 37,
    j = 38,
    k = 39,
    l = 40,
    m = 41,
    n = 42,
    o = 43,
    p = 44,
    q = 45,
    r = 46,
    s = 47,
    t = 48,
    u = 49,
    v = 50,
    w = 51,
    x = 52,
    y = 53,
    z = 54,
    comma = 55,
    period = 56,
    alt_left = 57,
    alt_right = 58,
    shift_left = 59,
    shift_right = 60,
    tab = 61,
    space = 62,
    enter = 66,
    del = 67,
    grave = 68,
    minus = 69,
    equals = 70,
    left_bracket = 71,
    right_bracket = 72,
    backslash = 73,
    semicolon = 74,
    apostrophe = 75,
    slash = 76,
    menu = 82,
    page_up = 92,
    page_down = 93,
    escape = 111,
    forward_del = 112,
    ctrl_left = 113,
    ctrl_right = 114,
    caps_lock = 115,
    scroll_lock = 116,
    meta_left = 117,
    meta_right = 118,
    sysrq = 120,
    @"break" = 121,
    move_home = 122,
    move_end = 123,
    insert = 124,
    f1 = 131,
    f2 = 132,
    f3 = 133,
    f4 = 134,
    f5 = 135,
    f6 = 136,
    f7 = 137,
    f8 = 138,
    f9 = 139,
    f10 = 140,
    f11 = 141,
    f12 = 142,
    num_lock = 143,
    numpad_0 = 144,
    numpad_1 = 145,
    numpad_2 = 146,
    numpad_3 = 147,
    numpad_4 = 148,
    numpad_5 = 149,
    numpad_6 = 150,
    numpad_7 = 151,
    numpad_8 = 152,
    numpad_9 = 153,
    numpad_divide = 154,
    numpad_multiply = 155,
    numpad_subtract = 156,
    numpad_add = 157,
    numpad_dot = 158,
    numpad_comma = 159,
    numpad_enter = 160,
    numpad_equals = 161,
    muhenkan = 213,
    henkan = 214,
    katakana_hiragana = 215,
    yen = 216,
    ro = 217,
};

/// The wgz key of each `Keycode`, by name where the two agree and listed where they differ.
const keycode_keys = blk: {
    var t: [256]input.Key = @splat(.unidentified);
    const renamed = [_]struct { Keycode, input.Key }{
        .{ .back, .browser_back },           .{ .dpad_up, .arrow_up },          .{ .dpad_down, .arrow_down },
        .{ .dpad_left, .arrow_left },        .{ .dpad_right, .arrow_right },    .{ .del, .backspace },
        .{ .grave, .backquote },             .{ .equals, .equal },              .{ .left_bracket, .bracket_left },
        .{ .right_bracket, .bracket_right }, .{ .apostrophe, .quote },          .{ .menu, .context_menu },
        .{ .forward_del, .delete },          .{ .ctrl_left, .control_left },    .{ .ctrl_right, .control_right },
        .{ .sysrq, .print_screen },          .{ .@"break", .pause },            .{ .move_home, .home },
        .{ .move_end, .end },                .{ .numpad_dot, .numpad_decimal }, .{ .numpad_equals, .numpad_equal },
        .{ .muhenkan, .non_convert },        .{ .henkan, .convert },            .{ .katakana_hiragana, .kana_mode },
        .{ .yen, .intl_yen },                .{ .ro, .intl_ro },
    };
    for (std.enums.values(Keycode)) |code| {
        const name = @tagName(code);
        const key_name = if (name[0] >= '0' and name[0] <= '9') "digit" ++ name else if (std.mem.startsWith(u8, name, "numpad_") and name.len == 8) "numpad" ++ name[7..] else name;
        if (@hasField(input.Key, key_name)) t[@backingInt(code)] = @field(input.Key, key_name);
    }
    for (renamed) |r| t[@backingInt(r[0])] = r[1];
    break :blk t;
};

/// The wgz key of an `AKEYCODE_*`; `.unidentified` for one that names no wgz key (volume, media, a gamepad button).
pub fn keyFromKeycode(code: u32) input.Key {
    return if (code < keycode_keys.len) keycode_keys[code] else .unidentified;
}

/// The wgz key of a key event: its scan code's (`input.keyFromEvdev`), else its key code's.
pub fn keyOf(scan: u32, keycode: u32) input.Key {
    const by_scan = if (scan <= std.math.maxInt(u16)) input.keyFromEvdev(@intCast(scan)) else .unidentified;
    return if (by_scan != .unidentified) by_scan else keyFromKeycode(keycode);
}

/// `AMETA_*`, the bits of `AKeyEvent_getMetaState`.
pub const meta = struct {
    pub const shift_on: u32 = 0x1;
    pub const alt_on: u32 = 0x2;
    pub const alt_left_on: u32 = 0x10;
    pub const alt_right_on: u32 = 0x20;
    pub const ctrl_on: u32 = 0x1000;
    pub const ctrl_left_on: u32 = 0x2000;
    pub const ctrl_right_on: u32 = 0x4000;
    pub const meta_on: u32 = 0x10000;
    pub const meta_left_on: u32 = 0x20000;
    pub const meta_right_on: u32 = 0x40000;
    pub const caps_lock_on: u32 = 0x100000;
};

/// The modifiers of a meta state (Android's is the state after the event, as `input.Mods` wants).
pub fn modsOf(state: u32) input.Mods {
    return .{
        .shift = state & meta.shift_on != 0,
        .ctrl = state & meta.ctrl_on != 0,
        .alt = state & meta.alt_on != 0,
        .super = state & meta.meta_on != 0,
        .caps = state & meta.caps_lock_on != 0,
    };
}

/// The meta state to ask `KeyCharacterMap.get` with: Control and Meta cleared, and Alt unless it is the right one (AltGr).
pub fn charMeta(state: u32) u32 {
    var s = state & ~(meta.ctrl_on | meta.ctrl_left_on | meta.ctrl_right_on | meta.meta_on | meta.meta_left_on | meta.meta_right_on);
    if (s & meta.alt_right_on == 0) s &= ~(meta.alt_on | meta.alt_left_on);
    return s;
}

/// The meta state `charMeta` gives with Alt cleared too: asked when the layout has no character for the right Alt.
pub fn charMetaNoAlt(state: u32) u32 {
    return charMeta(state) & ~(meta.alt_on | meta.alt_left_on | meta.alt_right_on);
}

/// `KeyEvent.char` from what `KeyCharacterMap.get` answered: 0 for nothing, a dead key (`COMBINING_ACCENT`, the sign bit), or a
/// control character.
pub fn charOf(unicode: i32) u21 {
    if (unicode <= 0) return 0;
    const cp: u32 = @intCast(unicode);
    return if (input.isTextCodepoint(cp)) @intCast(cp) else 0;
}

/// `AKEY_EVENT_ACTION_*`.
pub const Action = enum(u8) { down = 0, up = 1, multiple = 2, _ };

/// `AKEY_EVENT_FLAG_CANCELED`, a bit of `AKeyEvent_getFlags`: the `up` withdraws its press (`KeyEvent.cancelled`).
pub const flag_canceled: u32 = 0x20;

/// One `AKeyEvent`: what `Keyboard` needs of it.
pub const KeyRecord = struct {
    /// `AKeyEvent_getAction`.
    action: u32,
    /// `AKeyEvent_getKeyCode`.
    keycode: u32,
    /// `AKeyEvent_getScanCode`: the evdev code, 0 for an injected or virtual key.
    scancode: u32,
    /// `AKeyEvent_getMetaState`.
    meta: u32,
    /// `AKeyEvent_getRepeatCount`.
    repeat: u32 = 0,
    /// `AKeyEvent_getFlags`: `flag_canceled` is the one read.
    flags: u32 = 0,
    /// `AKeyEvent_getEventTime`, nanoseconds of `CLOCK_MONOTONIC`.
    time_ns: i64,
    /// `charOf` the character map's answer for the key code and `charMeta` (the host asks over JNI).
    char: u21 = 0,
};

/// Turns `KeyRecord`s into wgz key events, tracking the keys down so focus loss can release them.
pub const Keyboard = struct {
    held: input.HeldKeys = .{},
    /// The `char` of each key's last `down`, given again with its release.
    chars: [256]u21 = @splat(0),
    /// The modifiers of the last event.
    mods: input.Mods = .{},
    time_ms: u32 = 0,

    /// Delivers the event's `input.KeyEvent` to `sink.push(input.InputEvent)` and answers whether the event is the app's (a key wgz
    /// names; the others, volume and media keys, go back to the system). An `up` of a key that is not down is dropped: its `down`
    /// went elsewhere, or focus loss released it already. `multiple` (a string of characters) is not a key event.
    pub fn translate(self: *Keyboard, r: KeyRecord, sink: anytype) bool {
        const phase: input.KeyPhase = switch (@as(Action, @fromBackingInt(@intCast(@as(u8, @truncate(r.action)))))) {
            .down => .down,
            .up => .up,
            else => return false,
        };
        const key = keyOf(r.scancode, r.keycode);
        if (phase == .up and key != .unidentified and !self.isDown(key)) return true;
        self.mods = modsOf(r.meta);
        self.time_ms = @truncate(@as(u64, @bitCast(@divTrunc(r.time_ns, 1_000_000))));
        const ev: input.KeyEvent = .{
            .key = key,
            .phase = phase,
            .repeat = phase == .down and r.repeat > 0,
            .cancelled = phase == .up and r.flags & flag_canceled != 0,
            .mods = self.mods,
            .time_ms = self.time_ms,
            .char = r.char,
        };
        if (phase == .down) self.chars[@backingInt(key)] = r.char;
        self.held.track(ev);
        sink.push(.{ .key = ev });
        return key != .unidentified;
    }

    /// Focus is going: an `up` for every key still down, lowest first, each with the modifiers its release leaves and the `char`
    /// of its `down`, and cancelled, as the release Android sends for it is (whichever comes first, the other is dropped).
    pub fn releaseAll(self: *Keyboard, sink: anytype) void {
        while (self.held.drain()) |k| {
            switch (k) {
                .shift_left, .shift_right => self.mods.shift = self.isDown(.shift_left) or self.isDown(.shift_right),
                .control_left, .control_right => self.mods.ctrl = self.isDown(.control_left) or self.isDown(.control_right),
                .alt_left, .alt_right => self.mods.alt = self.isDown(.alt_left) or self.isDown(.alt_right),
                .meta_left, .meta_right => self.mods.super = self.isDown(.meta_left) or self.isDown(.meta_right),
                else => {},
            }
            sink.push(.{ .key = .{ .key = k, .phase = .up, .cancelled = true, .mods = self.mods, .time_ms = self.time_ms, .char = self.chars[@backingInt(k)] } });
        }
    }

    fn isDown(self: *const Keyboard, key: input.Key) bool {
        var probe = self.held;
        probe.release(key);
        return !std.meta.eql(probe, self.held);
    }
};

// ---------------------------------------------------------------- tests

const T = std.testing;

test "every AKEYCODE listed names a wgz key" {
    // An AKEYCODE that names no key fails as "expected null, found" it.
    for (std.enums.values(Keycode)) |code| try T.expectEqual(@as(?Keycode, null), if (keyFromKeycode(@backingInt(code)) == .unidentified) code else null);
    try T.expectEqual(input.Key.browser_back, keyFromKeycode(4));
    try T.expectEqual(input.Key.digit0, keyFromKeycode(7));
    try T.expectEqual(input.Key.numpad7, keyFromKeycode(151));
    try T.expectEqual(input.Key.backspace, keyFromKeycode(67));
    try T.expectEqual(input.Key.delete, keyFromKeycode(112));
    try T.expectEqual(input.Key.unidentified, keyFromKeycode(24)); // VOLUME_UP
    try T.expectEqual(input.Key.unidentified, keyFromKeycode(0x10000));
}

test "the scan code and key code agree as Android's Generic.kl pairs them" {
    // Every `key <scan> <AKEYCODE>` line of the a2-api35 image's /system/usr/keylayout/Generic.kl whose key code wgz names.
    const pairs = [_]struct { u16, Keycode }{
        .{ 1, .escape },        .{ 2, .@"1" },            .{ 3, .@"2" },        .{ 4, .@"3" },               .{ 5, .@"4" },
        .{ 6, .@"5" },          .{ 7, .@"6" },            .{ 8, .@"7" },        .{ 9, .@"8" },               .{ 10, .@"9" },
        .{ 11, .@"0" },         .{ 12, .minus },          .{ 13, .equals },     .{ 14, .del },               .{ 15, .tab },
        .{ 16, .q },            .{ 17, .w },              .{ 18, .e },          .{ 19, .r },                 .{ 20, .t },
        .{ 21, .y },            .{ 22, .u },              .{ 23, .i },          .{ 24, .o },                 .{ 25, .p },
        .{ 26, .left_bracket }, .{ 27, .right_bracket },  .{ 28, .enter },      .{ 29, .ctrl_left },         .{ 30, .a },
        .{ 31, .s },            .{ 32, .d },              .{ 33, .f },          .{ 34, .g },                 .{ 35, .h },
        .{ 36, .j },            .{ 37, .k },              .{ 38, .l },          .{ 39, .semicolon },         .{ 40, .apostrophe },
        .{ 41, .grave },        .{ 42, .shift_left },     .{ 43, .backslash },  .{ 44, .z },                 .{ 45, .x },
        .{ 46, .c },            .{ 47, .v },              .{ 48, .b },          .{ 49, .n },                 .{ 50, .m },
        .{ 51, .comma },        .{ 52, .period },         .{ 53, .slash },      .{ 54, .shift_right },       .{ 55, .numpad_multiply },
        .{ 56, .alt_left },     .{ 57, .space },          .{ 58, .caps_lock },  .{ 59, .f1 },                .{ 60, .f2 },
        .{ 61, .f3 },           .{ 62, .f4 },             .{ 63, .f5 },         .{ 64, .f6 },                .{ 65, .f7 },
        .{ 66, .f8 },           .{ 67, .f9 },             .{ 68, .f10 },        .{ 69, .num_lock },          .{ 70, .scroll_lock },
        .{ 71, .numpad_7 },     .{ 72, .numpad_8 },       .{ 73, .numpad_9 },   .{ 74, .numpad_subtract },   .{ 75, .numpad_4 },
        .{ 76, .numpad_5 },     .{ 77, .numpad_6 },       .{ 78, .numpad_add }, .{ 79, .numpad_1 },          .{ 80, .numpad_2 },
        .{ 81, .numpad_3 },     .{ 82, .numpad_0 },       .{ 83, .numpad_dot }, .{ 86, .backslash },         .{ 87, .f11 },
        .{ 88, .f12 },          .{ 89, .ro },             .{ 92, .henkan },     .{ 93, .katakana_hiragana }, .{ 94, .muhenkan },
        .{ 95, .numpad_comma }, .{ 96, .numpad_enter },   .{ 97, .ctrl_right }, .{ 98, .numpad_divide },     .{ 99, .sysrq },
        .{ 100, .alt_right },   .{ 102, .move_home },     .{ 103, .dpad_up },   .{ 104, .page_up },          .{ 105, .dpad_left },
        .{ 106, .dpad_right },  .{ 107, .move_end },      .{ 108, .dpad_down }, .{ 109, .page_down },        .{ 110, .insert },
        .{ 111, .forward_del }, .{ 117, .numpad_equals }, .{ 119, .@"break" },  .{ 121, .numpad_comma },     .{ 124, .yen },
        .{ 125, .meta_left },   .{ 126, .meta_right },    .{ 127, .menu },      .{ 139, .menu },             .{ 158, .back },
        .{ 177, .page_up },     .{ 178, .page_down },     .{ 465, .escape },    .{ 466, .f1 },               .{ 467, .f2 },
        .{ 468, .f3 },          .{ 469, .f4 },            .{ 470, .f5 },        .{ 471, .f6 },               .{ 472, .f7 },
        .{ 473, .f8 },          .{ 474, .f9 },            .{ 475, .f10 },       .{ 476, .f11 },              .{ 477, .f12 },
        .{ 478, .@"1" },        .{ 479, .@"2" },          .{ 480, .d },         .{ 481, .e },                .{ 482, .f },
        .{ 483, .s },           .{ 484, .b },
    };
    for (pairs) |p| {
        const by_code = keyFromKeycode(@backingInt(p[1]));
        // KEY_102ND is the ISO key by the backslash, which Android folds into BACKSLASH; the scan code keeps it apart.
        const want = if (p[0] == 86) input.Key.intl_backslash else by_code;
        // The scan code and keycode are in both strings, so a mismatch names them.
        var want_buf: [64]u8 = undefined;
        var got_buf: [64]u8 = undefined;
        const fmt = "scan {d}, AKEYCODE_{t}: {t}";
        try T.expectEqualStrings(try std.fmt.bufPrint(&want_buf, fmt, .{ p[0], p[1], want }), try std.fmt.bufPrint(&got_buf, fmt, .{ p[0], p[1], keyOf(p[0], @backingInt(p[1])) }));
    }
}

test "keyOf: the scan code's key, else the key code's" {
    try T.expectEqual(input.Key.a, keyOf(30, 29));
    try T.expectEqual(input.Key.a, keyOf(30, 0)); // a layout that moves the key code keeps the position
    try T.expectEqual(input.Key.a, keyOf(0, 29)); // `input keyevent`: no scan code
    try T.expectEqual(input.Key.browser_back, keyOf(0, 4));
    try T.expectEqual(input.Key.browser_back, keyOf(158, 4));
    try T.expectEqual(input.Key.context_menu, keyOf(139, 82)); // a scan code wgz has no key for
    try T.expectEqual(input.Key.unidentified, keyOf(115, 24)); // KEY_VOLUMEUP
    try T.expectEqual(input.Key.unidentified, keyOf(0x10000, 0));
}

test "modsOf reads the meta state" {
    try T.expectEqual(input.Mods{}, modsOf(0));
    try T.expectEqual(input.Mods{ .shift = true, .caps = true }, modsOf(meta.shift_on | 0x40 | meta.caps_lock_on));
    try T.expectEqual(input.Mods{ .ctrl = true, .alt = true, .super = true }, modsOf(meta.ctrl_on | meta.alt_on | meta.meta_on));
}

test "charMeta: Control, Meta and the left Alt do not change the character; the right Alt does" {
    const shift = meta.shift_on | 0x40;
    try T.expectEqual(shift, charMeta(shift | meta.ctrl_on | meta.ctrl_left_on));
    try T.expectEqual(shift, charMeta(shift | meta.meta_on | meta.meta_right_on));
    try T.expectEqual(shift, charMeta(shift | meta.alt_on | meta.alt_left_on));
    const altgr = meta.alt_on | meta.alt_right_on;
    try T.expectEqual(altgr | meta.caps_lock_on, charMeta(altgr | meta.caps_lock_on | meta.ctrl_on));
    try T.expectEqual(@as(u32, meta.caps_lock_on), charMetaNoAlt(altgr | meta.caps_lock_on));
}

test "charOf: a text character, or 0 for none, a dead key or a control character" {
    try T.expectEqual(@as(u21, 'a'), charOf('a'));
    try T.expectEqual(@as(u21, 0x20AC), charOf(0x20AC));
    try T.expectEqual(@as(u21, ' '), charOf(' '));
    try T.expectEqual(@as(u21, 0), charOf(0));
    try T.expectEqual(@as(u21, 0), charOf(@bitCast(@as(u32, 0x8000_0000 | 0x0301)))); // COMBINING_ACCENT | acute
    try T.expectEqual(@as(u21, 0), charOf('\n'));
    try T.expectEqual(@as(u21, 0), charOf(0x7F));
}

/// What a translation delivered, for the tests.
const Recorder = struct {
    events: [32]input.KeyEvent = undefined,
    len: usize = 0,

    fn push(r: *Recorder, ev: input.InputEvent) void {
        r.events[r.len] = ev.key;
        r.len += 1;
    }

    fn slice(r: *const Recorder) []const input.KeyEvent {
        return r.events[0..r.len];
    }
};

fn record(action: Action, keycode: u32, scancode: u32, state: u32, char: u21) KeyRecord {
    return .{ .action = @backingInt(action), .keycode = keycode, .scancode = scancode, .meta = state, .time_ns = 5_000_000, .char = char };
}

test "a key's down, repeat and up, with its modifiers and character" {
    var k: Keyboard = .{};
    var r: Recorder = .{};
    try T.expect(k.translate(record(.down, 59, 42, meta.shift_on, 0), &r));
    try T.expect(k.translate(record(.down, 29, 30, meta.shift_on, 'A'), &r));
    var again = record(.down, 29, 30, meta.shift_on, 'A');
    again.repeat = 1;
    try T.expect(k.translate(again, &r));
    try T.expect(k.translate(record(.up, 29, 30, meta.shift_on, 'A'), &r));
    try T.expect(k.translate(record(.up, 59, 42, 0, 0), &r));
    const e = r.slice();
    try T.expectEqual(@as(usize, 5), e.len);
    try T.expectEqual(input.KeyEvent{ .key = .shift_left, .phase = .down, .mods = .{ .shift = true }, .time_ms = 5 }, e[0]);
    try T.expectEqual(input.KeyEvent{ .key = .a, .phase = .down, .mods = .{ .shift = true }, .time_ms = 5, .char = 'A' }, e[1]);
    try T.expect(e[2].repeat and e[2].phase == .down);
    try T.expectEqual(input.KeyEvent{ .key = .a, .phase = .up, .mods = .{ .shift = true }, .time_ms = 5, .char = 'A' }, e[3]);
    try T.expectEqual(input.KeyEvent{ .key = .shift_left, .phase = .up, .time_ms = 5 }, e[4]);
}

test "a cancelled up (FLAG_CANCELED, Back slid off) is delivered cancelled and releases the key; a plain up is not cancelled" {
    var k: Keyboard = .{};
    var r: Recorder = .{};
    try T.expect(k.translate(record(.down, 4, 0, 0, 0), &r));
    var withdrawn = record(.up, 4, 0, 0, 0);
    withdrawn.flags = flag_canceled;
    try T.expect(k.translate(withdrawn, &r));
    try T.expect(k.translate(record(.up, 4, 0, 0, 0), &r)); // dropped: the key is up already
    try T.expect(k.translate(record(.down, 4, 0, 0, 0), &r));
    try T.expect(k.translate(record(.up, 4, 0, 0, 0), &r));
    const e = r.slice();
    try T.expectEqual(@as(usize, 4), e.len);
    try T.expect(!e[0].cancelled);
    try T.expectEqual(input.KeyEvent{ .key = .browser_back, .phase = .up, .cancelled = true, .time_ms = 5 }, e[1]);
    try T.expect(!e[2].cancelled and !e[3].cancelled and e[3].phase == .up);
}

test "Back is a key the app gets; a key wgz does not name is delivered but left to the system" {
    var k: Keyboard = .{};
    var r: Recorder = .{};
    try T.expect(k.translate(record(.down, 4, 0, 0, 0), &r));
    try T.expect(k.translate(record(.up, 4, 0, 0, 0), &r));
    try T.expect(!k.translate(record(.down, 24, 115, 0, 0), &r)); // VOLUME_UP
    try T.expect(!k.translate(record(.up, 24, 115, 0, 0), &r));
    try T.expectEqual(@as(usize, 4), r.len);
    try T.expectEqual(input.Key.browser_back, r.slice()[0].key);
    try T.expectEqual(input.Key.unidentified, r.slice()[3].key);
}

test "an up for a key that is not down is dropped, and a string of characters is no key event" {
    var k: Keyboard = .{};
    var r: Recorder = .{};
    try T.expect(k.translate(record(.up, 29, 30, 0, 'a'), &r));
    try T.expect(!k.translate(record(.multiple, 0, 0, 0, 0), &r));
    try T.expectEqual(@as(usize, 0), r.len);
}

test "focus loss releases every key down, lowest first, cancelled, each with the modifiers its release leaves" {
    var k: Keyboard = .{};
    var r: Recorder = .{};
    const held = meta.shift_on | meta.ctrl_on;
    _ = k.translate(record(.down, 113, 29, meta.ctrl_on, 0), &r);
    _ = k.translate(record(.down, 59, 42, held, 0), &r);
    _ = k.translate(record(.down, 60, 54, held, 0), &r);
    _ = k.translate(record(.down, 117, 125, held | meta.meta_on, 0), &r);
    _ = k.translate(record(.down, 57, 56, held | meta.meta_on | meta.alt_on, 0), &r);
    _ = k.translate(record(.down, 30, 48, held | meta.meta_on | meta.alt_on, 'B'), &r);
    r.len = 0;
    k.releaseAll(&r);
    const e = r.slice();
    try T.expectEqual(@as(usize, 6), e.len);
    for (e) |x| try T.expect(x.phase == .up and x.cancelled);
    try T.expectEqual(input.KeyEvent{ .key = .b, .phase = .up, .cancelled = true, .mods = .{ .shift = true, .ctrl = true, .alt = true, .super = true }, .time_ms = 5, .char = 'B' }, e[0]);
    try T.expectEqual(input.Key.shift_left, e[1].key);
    try T.expect(e[1].mods.shift); // the right one is still down
    try T.expectEqual(input.Key.shift_right, e[2].key);
    try T.expectEqual(input.Mods{ .ctrl = true, .alt = true, .super = true }, e[2].mods);
    try T.expectEqual(input.Key.control_left, e[3].key);
    try T.expectEqual(input.Mods{ .alt = true, .super = true }, e[3].mods);
    try T.expectEqual(input.Key.alt_left, e[4].key);
    try T.expectEqual(input.Mods{ .super = true }, e[4].mods);
    try T.expectEqual(input.Key.meta_left, e[5].key);
    try T.expectEqual(input.Mods{}, e[5].mods);
    r.len = 0;
    k.releaseAll(&r);
    try T.expectEqual(@as(usize, 0), r.len);
}

test "recorded: the emulator's hardware keyboard typing Hi! (adb emu event text)" {
    // keycode, scan code, meta state and the character map's answer of each event, as `debug.wgz.record_input` logged them on
    // a2-api35; downs and ups alternate as listed.
    const events = [_]struct { Action, u32, u32, u32, u21 }{
        .{ .down, 59, 42, 0x41, 0 }, .{ .down, 36, 35, 0x41, 'H' }, .{ .up, 36, 35, 0x41, 'H' }, .{ .up, 59, 42, 0, 0 },
        .{ .down, 37, 23, 0, 'i' },  .{ .up, 37, 23, 0, 'i' },      .{ .down, 59, 42, 0x41, 0 }, .{ .down, 8, 2, 0x41, '!' },
        .{ .up, 8, 2, 0x41, '!' },   .{ .up, 59, 42, 0, 0 },
    };
    var k: Keyboard = .{};
    var r: Recorder = .{};
    for (events) |e| try T.expect(k.translate(record(e[0], e[1], e[2], e[3], e[4]), &r));
    const want = [_]struct { input.Key, input.KeyPhase, bool, u21 }{
        .{ .shift_left, .down, true, 0 }, .{ .h, .down, true, 'H' },       .{ .h, .up, true, 'H' },          .{ .shift_left, .up, false, 0 },
        .{ .i, .down, false, 'i' },       .{ .i, .up, false, 'i' },        .{ .shift_left, .down, true, 0 }, .{ .digit1, .down, true, '!' },
        .{ .digit1, .up, true, '!' },     .{ .shift_left, .up, false, 0 },
    };
    for (r.slice(), want) |got, w| try T.expectEqual(input.KeyEvent{ .key = w[0], .phase = w[1], .mods = .{ .shift = w[2] }, .time_ms = 5, .char = w[3] }, got);
}
