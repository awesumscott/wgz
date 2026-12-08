//! Platform-neutral input: the pointer and keyboard event types a window backend forwards and the
//! thread-safe queue the host or engine drains. Also holds the pure numeric mappings from Win32
//! constants (and the text helpers shared with the web host), kept here (not in the Windows-only
//! file) so they are unit-tested on every host.
const std = @import("std");

/// Threading primitives (bounded queue, spin lock, waker) shared by the input queue and wgz's frame loop; `wgz.sync` re-exports it.
pub const sync = @import("sync.zig");

/// Device class behind a pointer.
pub const PointerKind = enum(u8) { mouse, touch, pen, touchpad, unknown };

/// What happened. `down`/`up` mark contact start/end (first button down, last button up);
/// other button changes arrive as `move` with `button` set. `hover` is `move` with `in_contact == false`.
pub const PointerPhase = enum(u8) { down, move, up, cancel, enter, leave, wheel };

/// A single button.
pub const Button = enum(u8) { none, primary, secondary, middle, x1, x2 };

/// Button state bits (primary = left mouse / touch contact / pen tip).
pub const Buttons = packed struct(u8) {
    primary: bool = false,
    secondary: bool = false,
    middle: bool = false,
    x1: bool = false,
    x2: bool = false,
    _pad: u3 = 0,

    /// True when any button is down.
    pub fn any(self: Buttons) bool {
        return @as(u8, @bitCast(self)) != 0;
    }
};

/// One pointer event. Positions are physical pixels relative to the surface's client origin.
pub const PointerEvent = struct {
    /// Stable for the life of one contact (touch/pen) or constant for the mouse.
    id: u32,
    kind: PointerKind,
    phase: PointerPhase,
    x: f32,
    y: f32,
    /// State after this event.
    buttons: Buttons = .{},
    /// For `down`/`up`/button-change moves: which button changed.
    button: Button = .none,
    in_contact: bool = false,
    /// 0..1 (pen pressure; 1 while in contact for other devices).
    pressure: f32 = 0,
    /// Wheel travel in notches for `wheel` (positive = away from the user / right).
    wheel_x: f32 = 0,
    wheel_y: f32 = 0,
    /// What the source reported for a `wheel` event; `wheel_x`/`wheel_y` are in notches either way.
    wheel_unit: WheelUnit = .notch,
    /// Platform timestamp in milliseconds.
    time_ms: u32 = 0,
};

/// How a wheel device reported its travel (`PointerEvent.wheel_unit`). The deltas are notches in both cases; the unit says
/// how the source measured them.
pub const WheelUnit = enum(u8) {
    /// Detents: Win32 deltas that are whole multiples of `WHEEL_DELTA` (120), DOM `deltaMode` line or page, X11 scroll
    /// buttons and valuators. Scroll by the system's lines per notch (`Metrics.lines_per_notch`).
    notch,
    /// Precise, fractional travel: Win32 deltas that are not a whole notch (a precision touchpad, a free-spinning
    /// wheel), DOM `deltaMode` pixel (one notch is `web_pixels_per_notch`). It does not mean a touchpad: Chromium reports
    /// a mouse notch in pixel mode too. Scroll proportionally, not by whole lines.
    smooth,
};

/// DOM pixel-mode wheel delta that counts as one notch (what Chromium reports for one mouse detent at 100% zoom).
pub const web_pixels_per_notch: f64 = 100;
/// DOM line-mode wheel delta that counts as one notch (what Firefox reports for one mouse detent).
pub const web_lines_per_notch: f64 = 3;

/// `Metrics.lines_per_notch` / `chars_per_notch` value for "scroll a page (or a screen's width) per notch"
/// (`WHEEL_PAGESCROLL`).
pub const wheel_page: u32 = std.math.maxInt(u32);

/// Surface geometry and the system settings that scale input. `scale` is the UI scale factor: 1.0 at 96 dpi on Windows
/// (dpi / 96), the exact `devicePixelRatio` on the web (browser zoom makes it fractional, e.g. 1.1 or 0.9).
pub const Metrics = struct {
    width: u32,
    height: u32,
    scale: f32 = 1.0,
    /// The display's refresh interval in nanoseconds, from the monitor the window is on; 0 when unknown (the web, which has no
    /// source, a Linux display whose mode reports no rate, and a driver that reports none).
    refresh_ns: u32 = 0,
    /// Lines to scroll per vertical wheel notch (Windows `SPI_GETWHEELSCROLLLINES`): 3 where the system has no setting,
    /// `wheel_page` for a page, 0 when the user turned wheel scrolling off.
    lines_per_notch: u32 = 3,
    /// Characters to scroll per horizontal wheel notch (Windows `SPI_GETWHEELSCROLLCHARS`), with the same special values.
    chars_per_notch: u32 = 3,
    /// The content area inside cutouts and system bars, in the surface's physical pixels (Android); null where the whole surface
    /// is content, as on every other platform. `safeArea` answers either way.
    safe: ?Rect = null,

    /// The content area: `safe`, or the whole surface.
    pub fn safeArea(self: Metrics) Rect {
        return self.safe orelse .{ .width = @floatFromInt(self.width), .height = @floatFromInt(self.height) };
    }
};

test "safeArea is the whole surface unless a platform reports a content area" {
    const whole: Metrics = .{ .width = 800, .height = 600 };
    try std.testing.expectEqual(Rect{ .width = 800, .height = 600 }, whole.safeArea());
    const inset: Metrics = .{ .width = 1080, .height = 2400, .safe = .{ .y = 63, .width = 1080, .height = 2274 } };
    try std.testing.expectEqual(Rect{ .y = 63, .width = 1080, .height = 2274 }, inset.safeArea());
}

/// The refresh interval in nanoseconds for a rational rate `num / den` hertz (a `DISPLAYCONFIG_RATIONAL`), rounded to the
/// nearest nanosecond; 0 (unknown) for a zero numerator or denominator or an interval over a second.
pub fn refreshNsFromRational(num: u32, den: u32) u32 {
    if (num == 0 or den == 0) return 0;
    const ns = (@as(u64, den) * 1_000_000_000 + num / 2) / num;
    return if (ns > 1_000_000_000) 0 else @intCast(ns);
}

/// An active display path as `QueryDisplayConfig` reports it: the GDI name of its source (`\\.\DISPLAY2`, nul-padded
/// UTF-16) and its target's refresh rate.
pub const DisplayPath = struct { source_name: [32]u16, rate_num: u32, rate_den: u32 };

/// The refresh interval of the path whose source name is `device` (a monitor's `szDevice`), or 0 when none matches or no
/// matching rate is usable. A mismatch is unknown, never another display's rate. In clone mode one source has several
/// paths (one per cloned display); the source then presents at the slowest of them, so the longest interval wins and a path
/// with an unusable rate is skipped.
pub fn refreshNsForDevice(paths: []const DisplayPath, device: [32]u16) u32 {
    var best: u32 = 0;
    for (paths) |p| {
        if (!std.mem.eql(u16, std.mem.sliceTo(&p.source_name, 0), std.mem.sliceTo(&device, 0))) continue;
        best = @max(best, refreshNsFromRational(p.rate_num, p.rate_den));
    }
    return best;
}

/// A Win32 wheel delta (the high word of `wParam` of `WM_MOUSEWHEEL`/`WM_POINTERWHEEL`) as notches and unit.
pub const WinWheel = struct { notches: f32, unit: WheelUnit };

/// Reads the wheel delta from a wheel message's `wParam`: a multiple of 120 is `notch`, anything else `smooth`.
pub fn wheelFromWin(wparam: usize) WinWheel {
    const delta: i16 = @truncate(@as(isize, @bitCast(wparam)) >> 16);
    return .{ .notches = @as(f32, @floatFromInt(delta)) / 120.0, .unit = if (@rem(delta, 120) == 0) .notch else .smooth };
}

/// Physical key, named after the DOM `KeyboardEvent.code` values (layout-independent: `.a` is the key at
/// the QWERTY "A" position whatever it types). The character a press types is `KeyEvent.char`; committed text comes from `InputEvent.text`.
/// The declaration order is the ordinal the web shim's table (`web/wgz.js`) uses; a test keeps the two in sync.
pub const Key = enum(u8) {
    unidentified,
    a,
    b,
    c,
    d,
    e,
    f,
    g,
    h,
    i,
    j,
    k,
    l,
    m,
    n,
    o,
    p,
    q,
    r,
    s,
    t,
    u,
    v,
    w,
    x,
    y,
    z,
    digit0,
    digit1,
    digit2,
    digit3,
    digit4,
    digit5,
    digit6,
    digit7,
    digit8,
    digit9,
    f1,
    f2,
    f3,
    f4,
    f5,
    f6,
    f7,
    f8,
    f9,
    f10,
    f11,
    f12,
    enter,
    escape,
    backspace,
    tab,
    space,
    minus,
    equal,
    bracket_left,
    bracket_right,
    backslash,
    semicolon,
    quote,
    backquote,
    comma,
    period,
    slash,
    intl_backslash,
    arrow_left,
    arrow_right,
    arrow_up,
    arrow_down,
    home,
    end,
    page_up,
    page_down,
    insert,
    delete,
    shift_left,
    shift_right,
    control_left,
    control_right,
    alt_left,
    alt_right,
    meta_left,
    meta_right,
    context_menu,
    caps_lock,
    num_lock,
    scroll_lock,
    pause,
    print_screen,
    numpad0,
    numpad1,
    numpad2,
    numpad3,
    numpad4,
    numpad5,
    numpad6,
    numpad7,
    numpad8,
    numpad9,
    numpad_add,
    numpad_subtract,
    numpad_multiply,
    numpad_divide,
    numpad_decimal,
    numpad_enter,
    numpad_equal,
    // Keys added later go after this point, so no earlier ordinal moves.
    /// The JIS key left of right Shift (`ろ`), and the ABNT2 `/?` key in the same place.
    intl_ro,
    /// The JIS key left of Backspace (`¥`).
    intl_yen,
    /// The JIS key right of Space (`変換`, Henkan).
    convert,
    /// The JIS key left of Space (`無変換`, Muhenkan).
    non_convert,
    /// The JIS key that switches hiragana and katakana (`カタカナ/ひらがな`).
    kana_mode,
    /// The numpad's second separator key (USB Keypad Comma): `.` on ABNT2, whose `numpad_decimal` types `,`.
    numpad_comma,
    /// Browser Back: a keyboard's Back key, and Android's Back (the system's back gesture and button).
    browser_back,
};

/// Key went down or came up.
pub const KeyPhase = enum(u8) { down, up };

/// Modifier state at the time of a key event (after the event, so pressing Shift reports `shift`).
/// On Windows AltGr arrives as `ctrl` + `alt` (the system synthesises a left Ctrl for it).
pub const Mods = packed struct(u8) {
    shift: bool = false,
    ctrl: bool = false,
    alt: bool = false,
    /// Windows key / Command / Meta.
    super: bool = false,
    /// Caps Lock is toggled on.
    caps: bool = false,
    _pad: u3 = 0,
};

/// One key transition. `repeat` is true for the auto-repeats of a held key (always false for `up`). Losing focus (`InputEvent.focus`
/// false) is preceded by an `up` for every key still down.
pub const KeyEvent = struct {
    key: Key,
    phase: KeyPhase,
    repeat: bool = false,
    /// True for an `up` that withdraws its press: the key is released, so key state stays right, but the app does not act on the
    /// press, as Android apps ignore a cancelled release. Only Android has the notion (`AKEY_EVENT_FLAG_CANCELED`: Back pressed on
    /// the navigation bar and slid off, and the releases of focus loss); false on every other platform and for every `down`.
    cancelled: bool = false,
    mods: Mods = .{},
    /// Platform timestamp in milliseconds.
    time_ms: u32 = 0,
    /// The character this key types under the current layout and the modifiers held, as the DOM's `KeyboardEvent.key` gives
    /// for a printable key: one Unicode scalar, shifted or not (`A` with Shift or Caps Lock, `!`, an AltGr character,
    /// Space as U+0020), and the base character while Ctrl is held (Ctrl+C is `c`; Ctrl+Shift+C is `C`), never a control
    /// code. 0 for a key that types nothing (Enter, Tab, Backspace, arrows, F-keys and modifiers; the DOM names those, and
    /// `key` already does), for a dead key (the DOM's `Dead`; it types once the next key completes it), for a key whose
    /// output is not exactly one scalar. Set on `down`, `repeat` and
    /// `up` alike. It is `key`'s layout-aware companion, not the text stream: committed text, IME input and the result
    /// of a dead-key sequence still arrive only as `InputEvent.text`.
    char: u21 = 0,
};

/// The keys currently down, built from the key events a backend emits so focus loss can release them.
/// `.unidentified` is not tracked.
pub const HeldKeys = struct {
    bits: [2]u64 = .{ 0, 0 },

    fn slot(key: Key) struct { usize, u6 } {
        const n = @backingInt(key);
        return .{ n >> 6, @intCast(n & 63) };
    }

    /// Records a key going down.
    pub fn press(self: *HeldKeys, key: Key) void {
        if (key == .unidentified) return;
        const s = slot(key);
        self.bits[s[0]] |= @as(u64, 1) << s[1];
    }

    /// Records a key coming up.
    pub fn release(self: *HeldKeys, key: Key) void {
        const s = slot(key);
        self.bits[s[0]] &= ~(@as(u64, 1) << s[1]);
    }

    /// Applies a key event: `down` presses, `up` releases.
    pub fn track(self: *HeldKeys, ev: KeyEvent) void {
        if (ev.phase == .down) self.press(ev.key) else self.release(ev.key);
    }

    /// Removes and returns one held key (lowest ordinal first), or null when none is down. Call until null on focus loss.
    pub fn drain(self: *HeldKeys) ?Key {
        for (&self.bits, 0..) |*w, i| {
            if (w.* == 0) continue;
            const b: u6 = @intCast(@ctz(w.*));
            w.* &= w.* - 1;
            return @fromBackingInt(@intCast(i * 64 + b));
        }
        return null;
    }
};

/// Caret box in physical pixels relative to the surface's client origin; where the IME places its candidate window.
pub const Rect = struct {
    x: f32 = 0,
    y: f32 = 0,
    width: f32 = 0,
    height: f32 = 0,
};

/// Largest composition text one `Preedit` carries, in UTF-8 bytes. Longer text is cut at a codepoint boundary (the commit
/// still carries all of it).
pub const max_preedit_bytes = 256;

/// A byte range into a `Preedit`'s text (`start <= end`); `start == end` is a caret.
pub const PreeditRange = struct { start: u16, end: u16 };

/// The in-progress IME composition, for a consumer that draws it (`InputEvent.preedit`). The whole composition, not a delta;
/// an empty one clears it. Held inline so the event stays a plain value in the queue.
pub const Preedit = struct {
    /// Bytes of `bytes` in use.
    len: u16 = 0,
    bytes: [max_preedit_bytes]u8 = undefined,
    /// The caret, or the selected clause being converted, as byte offsets into `text()` on codepoint boundaries; null when
    /// the IME shows none.
    cursor: ?PreeditRange = null,

    /// The composition as UTF-8. Valid only while this value is alive.
    pub fn text(self: *const Preedit) []const u8 {
        return self.bytes[0..self.len];
    }

    /// True for the event that clears the composition.
    pub fn isEmpty(self: *const Preedit) bool {
        return self.len == 0;
    }

    /// Builds a preedit from UTF-8 text and a byte range. Text is cut at the first invalid sequence or at
    /// `max_preedit_bytes` on a codepoint boundary; the range is ordered and clamped to what was kept.
    pub fn fromUtf8(s: []const u8, cursor: ?PreeditRange) Preedit {
        var p: Preedit = .{};
        var n: usize = 0;
        while (n < s.len) {
            const w = std.unicode.utf8ByteSequenceLength(s[n]) catch break;
            if (n + w > s.len or n + w > max_preedit_bytes) break;
            _ = std.unicode.utf8Decode(s[n..][0..w]) catch break;
            n += w;
        }
        @memcpy(p.bytes[0..n], s[0..n]);
        p.len = @intCast(n);
        if (cursor) |c| p.cursor = orderedRange(@min(c.start, n), @min(c.end, n));
        return p;
    }

    /// Builds a preedit from UTF-16 units (Win32's composition string) and a range of unit indices, converted to byte
    /// offsets (an index between the halves of a pair to the offset before it). Lone surrogates become U+FFFD; truncation as in
    /// `fromUtf8`.
    pub fn fromUtf16(units: []const u16, cursor: ?PreeditRange) Preedit {
        var p: Preedit = .{};
        var i: usize = 0;
        var n: usize = 0;
        var cs: ?usize = null;
        var ce: ?usize = null;
        while (true) {
            if (cursor) |c| {
                if (i == c.start) cs = n;
                if (i == c.end) ce = n;
            }
            if (i >= units.len) break;
            const u = units[i];
            var cp: u21 = u;
            var step: usize = 1;
            if (u >= 0xD800 and u <= 0xDBFF and i + 1 < units.len and units[i + 1] >= 0xDC00 and units[i + 1] <= 0xDFFF) {
                cp = 0x10000 + ((@as(u21, u) - 0xD800) << 10) + (units[i + 1] - 0xDC00);
                step = 2;
                // An index between the halves falls before the pair.
                if (cursor) |c| {
                    if (i + 1 == c.start) cs = n;
                    if (i + 1 == c.end) ce = n;
                }
            } else if (u >= 0xD800 and u <= 0xDFFF) {
                cp = 0xFFFD;
            }
            const w = std.unicode.utf8CodepointSequenceLength(cp) catch unreachable;
            if (n + w > max_preedit_bytes) break;
            _ = std.unicode.utf8Encode(cp, p.bytes[n..]) catch unreachable;
            n += w;
            i += step;
        }
        p.len = @intCast(n);
        if (cursor != null) p.cursor = orderedRange(cs orelse n, ce orelse n);
        return p;
    }
};

fn orderedRange(a: usize, b: usize) PreeditRange {
    return .{ .start = @intCast(@min(a, b)), .end = @intCast(@max(a, b)) };
}

/// The span of the IME clause being converted, from `GCS_COMPATTR` bytes (one per UTF-16 unit of the composition): the first
/// run of `ATTR_TARGET_CONVERTED` (1) or `ATTR_TARGET_NOTCONVERTED` (5), as unit indices; null when no clause is targeted.
pub fn imeTargetRange(attrs: []const u8) ?PreeditRange {
    var start: ?usize = null;
    for (attrs, 0..) |a, i| {
        const target = a == 1 or a == 5;
        if (target and start == null) start = i;
        if (!target and start != null) return .{ .start = @intCast(start.?), .end = @intCast(i) };
    }
    if (start) |s| return .{ .start = @intCast(s), .end = @intCast(attrs.len) };
    return null;
}

/// Everything a window backend forwards.
pub const InputEvent = union(enum) {
    pointer: PointerEvent,
    /// Client size or scale changed.
    metrics: Metrics,
    /// Physical key transition; delivered whenever the surface has keyboard focus.
    key: KeyEvent,
    /// One committed Unicode codepoint, delivered only while text input is on (`setTextInput`). Never a
    /// control character (below 0x20, 0x7F, 0x80-0x9F) or a surrogate.
    text: u21,
    /// The surface gained (true) or lost (false) keyboard focus. Before a `false`, an `up` key event is delivered for every
    /// key still down, so after `focus == false` no key is down.
    focus: bool,
    /// The in-progress IME composition, delivered only when the consumer opted in (Win32 `ChildOptions.preedit`, web
    /// `start({ preedit: true })`; with it off the IME draws its own composition and none of these arrive) and only while text
    /// input is on. Each event is the whole composition; an empty one clears it, and always follows a cancelled composition.
    /// A commit is preceded by an empty preedit, so by the time its `text` events arrive nothing is composing. The commit
    /// itself is still `text`.
    preedit: Preedit,
    /// The user asked the window to close (Win32 `WM_CLOSE`, X11 `WM_DELETE_WINDOW`), in order with the input around it, so a
    /// frame loop sees it on its own tick and can stop before the surface goes. Delivered by a host window to the child
    /// attached to it (none attached: not delivered); nothing is destroyed, which stays with the host (`takeCloseRequest`,
    /// `close`). The web has none (the browser tab owns closing).
    close_request,
};

/// Simultaneous pointer contacts whose transitions (`enter`, `down`, `up`, `cancel`, `leave`) wgz's own queues (`InputQueue`,
/// the web host's queue) are guaranteed never to lose, even when the app does not drain between a contact's `enter` and its
/// `leave`. This is a
/// delivery guarantee of the queues, not a hardware limit: contacts beyond it are still delivered, only without that
/// undrained guarantee. Size per-contact tables from it.
pub const max_contacts = 256;

/// Transitions one contact can leave queued undrained: `enter`, `down`, `up` (or `cancel`) and `leave` (touch and pen get
/// enter/leave too, on Win32 and the web). Every queue wgz owns holds `transitions_per_contact * max_contacts` events, since
/// once moves are coalesced away nothing but transitions can be kept.
pub const transitions_per_contact = 4;

const queue_capacity = 1024;
comptime {
    if (queue_capacity < transitions_per_contact * max_contacts) @compileError("InputQueue must hold every transition of max_contacts contacts");
}

/// Thread-safe input queue: the window thread pushes, the host or engine drains. Pointer moves are coalesced only when full.
pub const InputQueue = EventQueue(queue_capacity);

/// The bounded event queue type with a chosen capacity (`InputQueue` is 1024); see `input_queue.zig` for the overflow policy.
pub const EventQueue = @import("input_queue.zig").EventQueue;

/// Pointer id used for the legacy (non-WM_POINTER) mouse.
pub const legacy_mouse_id: u32 = 0x8000_0000;

// ---------------------------------------------------------------- Win32 numeric mappings

/// WM_* message numbers used by the pointer path.
pub const wm = struct {
    pub const mousemove = 0x0200;
    pub const lbuttondown = 0x0201;
    pub const lbuttonup = 0x0202;
    pub const rbuttondown = 0x0204;
    pub const rbuttonup = 0x0205;
    pub const mbuttondown = 0x0207;
    pub const mbuttonup = 0x0208;
    pub const mousewheel = 0x020A;
    pub const xbuttondown = 0x020B;
    pub const xbuttonup = 0x020C;
    pub const mousehwheel = 0x020E;
    pub const pointerupdate = 0x0245;
    pub const pointerdown = 0x0246;
    pub const pointerup = 0x0247;
    pub const pointerenter = 0x0249;
    pub const pointerleave = 0x024A;
    pub const pointercapturechanged = 0x024C;
    pub const pointerwheel = 0x024E;
    pub const pointerhwheel = 0x024F;
    pub const keydown = 0x0100;
    pub const keyup = 0x0101;
    pub const char = 0x0102;
    pub const syskeydown = 0x0104;
    pub const syskeyup = 0x0105;
    pub const setfocus = 0x0007;
    pub const killfocus = 0x0008;
    pub const syschar = 0x0106;
    pub const sysdeadchar = 0x0107;
    pub const ime_startcomposition = 0x010D;
    pub const ime_endcomposition = 0x010E;
    pub const ime_composition = 0x010F;
    pub const ime_setcontext = 0x0281;
};

/// `WM_IME_COMPOSITION` lParam bits (`GCS_*`) and the `WM_IME_SETCONTEXT` flag that shows the IME's own composition window.
pub const gcs = struct {
    pub const compstr = 0x0008;
    pub const cursorpos = 0x0080;
    pub const compattr = 0x0010;
    pub const resultstr = 0x0800;
    pub const isc_showuicompositionwindow = 0x8000_0000;
};

/// POINTER_INPUT_TYPE to `PointerKind`.
pub fn kindFromWin(pt: u32) PointerKind {
    return switch (pt) {
        2 => .touch,
        3 => .pen,
        4 => .mouse,
        5 => .touchpad,
        else => .unknown,
    };
}

/// POINTER_FLAG_* bits.
pub const pf = struct {
    pub const incontact = 0x0004;
    pub const first = 0x0010;
    pub const second = 0x0020;
    pub const third = 0x0040;
    pub const fourth = 0x0080;
    pub const fifth = 0x0100;
    pub const canceled = 0x8000;
};

/// Button state from POINTER_INFO flags.
pub fn buttonsFromPointerFlags(flags: u32) Buttons {
    return .{
        .primary = flags & pf.first != 0,
        .secondary = flags & pf.second != 0,
        .middle = flags & pf.third != 0,
        .x1 = flags & pf.fourth != 0,
        .x2 = flags & pf.fifth != 0,
    };
}

/// POINTER_BUTTON_CHANGE_TYPE to the button that changed (down or up).
pub fn buttonFromChange(ct: u32) Button {
    return switch (ct) {
        1, 2 => .primary,
        3, 4 => .secondary,
        5, 6 => .middle,
        7, 8 => .x1,
        9, 10 => .x2,
        else => .none,
    };
}

/// Button state from a legacy mouse message's MK_* wParam bits.
pub fn buttonsFromMouseKeys(w: usize) Buttons {
    return .{ .primary = w & 0x1 != 0, .secondary = w & 0x2 != 0, .middle = w & 0x10 != 0, .x1 = w & 0x20 != 0, .x2 = w & 0x40 != 0 };
}

/// Phase for a WM_POINTER* message, or null for ones that carry no pointer state.
pub fn phaseFromPointerMessage(msg: u32) ?PointerPhase {
    return switch (msg) {
        wm.pointerupdate => .move,
        wm.pointerdown => .down,
        wm.pointerup => .up,
        wm.pointerenter => .enter,
        wm.pointerleave => .leave,
        wm.pointercapturechanged => .cancel,
        wm.pointerwheel, wm.pointerhwheel => .wheel,
        else => null,
    };
}

/// Phase for a WM_POINTER* message whose POINTER_INFO carries `flags`: `phaseFromPointerMessage`, except that an up with
/// POINTER_FLAG_CANCELED (a contact the system withdrew, such as a rejected palm) is `cancel`, as Android's `FLAG_CANCELED`.
pub fn phaseFromPointer(msg: u32, flags: u32) ?PointerPhase {
    const phase = phaseFromPointerMessage(msg) orelse return null;
    return if (phase == .up and flags & pf.canceled != 0) .cancel else phase;
}

// ---------------------------------------------------------------- keyboard mappings

const Pair = struct { u8, Key };

fn scanTable(comptime pairs: []const Pair) [256]Key {
    var t: [256]Key = @splat(.unidentified);
    for (pairs) |p| t[p[0]] = p[1];
    return t;
}

/// Set-1 make codes where the extended flag is clear. The QWERTY rows, digits and F1-F10 are contiguous runs.
const scan_base = blk: {
    var pairs: []const Pair = &.{
        .{ 0x01, .escape },         .{ 0x0C, .minus },          .{ 0x0D, .equal },           .{ 0x0E, .backspace },
        .{ 0x0F, .tab },            .{ 0x1A, .bracket_left },   .{ 0x1B, .bracket_right },   .{ 0x1C, .enter },
        .{ 0x1D, .control_left },   .{ 0x27, .semicolon },      .{ 0x28, .quote },           .{ 0x29, .backquote },
        .{ 0x2A, .shift_left },     .{ 0x2B, .backslash },      .{ 0x33, .comma },           .{ 0x34, .period },
        .{ 0x35, .slash },          .{ 0x36, .shift_right },    .{ 0x37, .numpad_multiply }, .{ 0x38, .alt_left },
        .{ 0x39, .space },          .{ 0x3A, .caps_lock },      .{ 0x45, .pause },           .{ 0x46, .scroll_lock },
        .{ 0x47, .numpad7 },        .{ 0x48, .numpad8 },        .{ 0x49, .numpad9 },         .{ 0x4A, .numpad_subtract },
        .{ 0x4B, .numpad4 },        .{ 0x4C, .numpad5 },        .{ 0x4D, .numpad6 },         .{ 0x4E, .numpad_add },
        .{ 0x4F, .numpad1 },        .{ 0x50, .numpad2 },        .{ 0x51, .numpad3 },         .{ 0x52, .numpad0 },
        .{ 0x53, .numpad_decimal }, .{ 0x56, .intl_backslash }, .{ 0x57, .f11 },             .{ 0x58, .f12 },
        .{ 0x59, .numpad_equal },   .{ 0x73, .intl_ro },        .{ 0x7D, .intl_yen },        .{ 0x79, .convert },
        .{ 0x7B, .non_convert },    .{ 0x70, .kana_mode },      .{ 0x7E, .numpad_comma },
    };
    const runs = [_]struct { u8, []const Key }{
        .{ 0x02, &.{ .digit1, .digit2, .digit3, .digit4, .digit5, .digit6, .digit7, .digit8, .digit9, .digit0 } },
        .{ 0x10, &.{ .q, .w, .e, .r, .t, .y, .u, .i, .o, .p } },
        .{ 0x1E, &.{ .a, .s, .d, .f, .g, .h, .j, .k, .l } },
        .{ 0x2C, &.{ .z, .x, .c, .v, .b, .n, .m } },
        .{ 0x3B, &.{ .f1, .f2, .f3, .f4, .f5, .f6, .f7, .f8, .f9, .f10 } },
    };
    for (runs) |run| for (run[1], 0..) |k, i| {
        pairs = pairs ++ &[_]Pair{.{ run[0] + i, k }};
    };
    break :blk scanTable(pairs);
};

/// Set-1 make codes with the extended flag (0xE0 prefix): the navigation cluster, right-hand modifiers and the numpad's Enter and Divide.
const scan_extended = scanTable(&.{
    .{ 0x1C, .numpad_enter }, .{ 0x1D, .control_right }, .{ 0x35, .numpad_divide }, .{ 0x37, .print_screen },
    .{ 0x38, .alt_right },    .{ 0x45, .num_lock },      .{ 0x47, .home },          .{ 0x48, .arrow_up },
    .{ 0x49, .page_up },      .{ 0x4B, .arrow_left },    .{ 0x4D, .arrow_right },   .{ 0x4F, .end },
    .{ 0x50, .arrow_down },   .{ 0x51, .page_down },     .{ 0x52, .insert },        .{ 0x53, .delete },
    .{ 0x5B, .meta_left },    .{ 0x5C, .meta_right },    .{ 0x5D, .context_menu },  .{ 0x6A, .browser_back },
});

/// Key for a Win32 key message's scan code (lParam bits 16-23, set-1 make code) and extended-key flag (bit 24).
/// Layout-independent, unlike the virtual-key code. Unknown scan codes give `.unidentified`.
pub fn keyFromScan(scan: u8, extended: bool) Key {
    return if (extended) scan_extended[scan] else scan_base[scan];
}

/// Keys by Linux evdev code (`linux/input-event-codes.h`), 0 up to `KEY_COMPOSE` (127), and `KEY_BACK` (158). The X11 keycode is the evdev code plus 8 and
/// Wayland's `wl_keyboard.key` is the evdev code itself.
const evdev_base = blk: {
    var pairs: []const Pair = &.{
        .{ 1, .escape },         .{ 12, .minus },          .{ 13, .equal },           .{ 14, .backspace },       .{ 15, .tab },
        .{ 26, .bracket_left },  .{ 27, .bracket_right },  .{ 28, .enter },           .{ 29, .control_left },    .{ 39, .semicolon },
        .{ 40, .quote },         .{ 41, .backquote },      .{ 42, .shift_left },      .{ 43, .backslash },       .{ 51, .comma },
        .{ 52, .period },        .{ 53, .slash },          .{ 54, .shift_right },     .{ 55, .numpad_multiply }, .{ 56, .alt_left },
        .{ 57, .space },         .{ 58, .caps_lock },      .{ 69, .num_lock },        .{ 70, .scroll_lock },     .{ 71, .numpad7 },
        .{ 72, .numpad8 },       .{ 73, .numpad9 },        .{ 74, .numpad_subtract }, .{ 75, .numpad4 },         .{ 76, .numpad5 },
        .{ 77, .numpad6 },       .{ 78, .numpad_add },     .{ 79, .numpad1 },         .{ 80, .numpad2 },         .{ 81, .numpad3 },
        .{ 82, .numpad0 },       .{ 83, .numpad_decimal }, .{ 86, .intl_backslash },  .{ 87, .f11 },             .{ 88, .f12 },
        .{ 96, .numpad_enter },  .{ 97, .control_right },  .{ 98, .numpad_divide },   .{ 99, .print_screen },    .{ 100, .alt_right },
        .{ 102, .home },         .{ 103, .arrow_up },      .{ 104, .page_up },        .{ 105, .arrow_left },     .{ 106, .arrow_right },
        .{ 107, .end },          .{ 108, .arrow_down },    .{ 109, .page_down },      .{ 110, .insert },         .{ 111, .delete },
        .{ 117, .numpad_equal }, .{ 119, .pause },         .{ 125, .meta_left },      .{ 126, .meta_right },     .{ 127, .context_menu },
        .{ 89, .intl_ro },       .{ 124, .intl_yen },      .{ 92, .convert },         .{ 94, .non_convert },     .{ 93, .kana_mode },
        .{ 121, .numpad_comma }, .{ 158, .browser_back },
    };
    const runs = [_]struct { u8, []const Key }{
        .{ 2, &.{ .digit1, .digit2, .digit3, .digit4, .digit5, .digit6, .digit7, .digit8, .digit9, .digit0 } },
        .{ 16, &.{ .q, .w, .e, .r, .t, .y, .u, .i, .o, .p } },
        .{ 30, &.{ .a, .s, .d, .f, .g, .h, .j, .k, .l } },
        .{ 44, &.{ .z, .x, .c, .v, .b, .n, .m } },
        .{ 59, &.{ .f1, .f2, .f3, .f4, .f5, .f6, .f7, .f8, .f9, .f10 } },
    };
    for (runs) |run| for (run[1], 0..) |k, i| {
        pairs = pairs ++ &[_]Pair{.{ run[0] + i, k }};
    };
    break :blk scanTable(pairs);
};

/// Key for a Linux evdev key code (X11 keycode minus 8; Wayland's `wl_keyboard.key`). Physical position, like `keyFromScan`, and the
/// assignment Chromium uses for `KeyboardEvent.code` on Linux. Unknown codes give `.unidentified`.
pub fn keyFromEvdev(code: u16) Key {
    return if (code < evdev_base.len) evdev_base[code] else .unidentified;
}

/// The evdev key code of `key`, or null for `.unidentified`: the inverse of `keyFromEvdev`.
pub fn evdevFromKey(key: Key) ?u16 {
    const code = evdev_of_key[@backingInt(key)];
    return if (code == 0) null else code;
}

/// `evdev_base` inverted; 0 (no key has it) for `.unidentified`.
const evdev_of_key = blk: {
    var t: [std.enums.values(Key).len]u16 = @splat(0);
    for (evdev_base, 0..) |k, code| if (k != .unidentified) {
        t[@backingInt(k)] = code;
    };
    break :blk t;
};

/// The scan code (bits 16-23) of a key message's lParam.
pub fn scanFromLParam(lparam: isize) u8 {
    return @truncate(@as(usize, @bitCast(lparam)) >> 16);
}

/// The extended-key flag (bit 24) of a key message's lParam.
pub fn extendedFromLParam(lparam: isize) bool {
    return (@as(usize, @bitCast(lparam)) >> 24) & 1 != 0;
}

/// True for the fake Shift that Windows injects around extended navigation keys while Shift or Num Lock is
/// active (scan 0x2A / 0x36 with the extended flag); wgz drops those.
pub fn isFakeShift(scan: u8, extended: bool) bool {
    return extended and (scan == 0x2A or scan == 0x36);
}

/// Phase of a WM_KEYDOWN/WM_SYSKEYDOWN/WM_KEYUP/WM_SYSKEYUP message, or null for other messages.
pub fn phaseFromKeyMessage(msg: u32) ?KeyPhase {
    return switch (msg) {
        wm.keydown, wm.syskeydown => .down,
        wm.keyup, wm.syskeyup => .up,
        else => null,
    };
}

/// True when a key-down message is an auto-repeat (lParam bit 30, the previous key state). Always false for key-up.
pub fn isRepeat(phase: KeyPhase, lparam: isize) bool {
    return phase == .down and (@as(usize, @bitCast(lparam)) >> 30) & 1 != 0;
}

/// True for the virtual keys whose scan code is shared with a numpad key and distinguished only by the extended flag:
/// the navigation cluster, Windows and menu keys, right-hand Ctrl and Alt, numpad Divide and Num Lock.
pub fn isExtendedVirtualKey(vk: u32) bool {
    return switch (vk) {
        0x21...0x28, 0x2C...0x2E, 0x5B...0x5D, 0x6F, 0x90, 0xA3, 0xA5 => true,
        else => false,
    };
}

/// Key for a message that carries no scan code (injected input): `vk` is the virtual key and `mapped` is
/// `MapVirtualKeyW(vk, MAPVK_VK_TO_VSC_EX)` (scan in the low byte, 0xE0 in the high byte for some extended keys).
pub fn keyFromVirtualKey(vk: u32, mapped: u32) Key {
    return keyFromScan(@truncate(mapped), mapped >> 8 == 0xE0 or isExtendedVirtualKey(vk));
}

/// Key for an ordinal of `Key` (what the web shim passes), or `.unidentified` when out of range.
pub fn keyFromOrdinal(n: u32) Key {
    return std.enums.fromInt(Key, n) orelse .unidentified;
}

/// Millisecond timestamp from a (fractional) web `timeStamp`: wraps modulo 2^32 like Win32 tick counts; garbage gives 0.
pub fn timeFromWeb(t: f64) u32 {
    if (!(t >= 0 and t < 1e15)) return 0;
    return @intFromFloat(@mod(t, 4294967296.0));
}

/// A `Preedit` from the web shim's UTF-8 composition and byte cursor range; `0xFFFFFFFF` as the start means no cursor.
pub fn preeditFromWeb(bytes: []const u8, cursor_start: u32, cursor_end: u32) Preedit {
    if (cursor_start == std.math.maxInt(u32)) return Preedit.fromUtf8(bytes, null);
    const hi = std.math.maxInt(u16);
    return Preedit.fromUtf8(bytes, .{ .start = @intCast(@min(cursor_start, hi)), .end = @intCast(@min(cursor_end, hi)) });
}

/// A `KeyEvent` from the raw values the web shim passes: the `Key` ordinal, the `Mods` bit pattern, a `timeStamp` and the
/// codepoint of `KeyboardEvent.key` (0 when that is a name such as `Enter` or `Dead`; anything that is not a text
/// codepoint also becomes 0).
pub fn keyEventFromWeb(ordinal: u32, down: bool, repeat: bool, mods: u32, time_ms: f64, char: u32) KeyEvent {
    return .{
        .char = if (isTextCodepoint(char)) @intCast(char) else 0,
        .key = keyFromOrdinal(ordinal),
        .phase = if (down) .down else .up,
        .repeat = down and repeat,
        .mods = @bitCast(@as(u8, @truncate(mods & 0x1F))),
        .time_ms = timeFromWeb(time_ms),
    };
}

// ---------------------------------------------------------------- web pointer / wheel / metrics mappings

/// DOM `PointerEvent.button` (0 primary, 1 middle, 2 secondary, 3 back, 4 forward; -1 none) to `Button`.
pub fn buttonFromDom(button: i32) Button {
    return switch (button) {
        0 => .primary,
        1 => .middle,
        2 => .secondary,
        3 => .x1,
        4 => .x2,
        else => .none,
    };
}

/// DOM `buttons` bitmask (1 primary, 2 secondary, 4 middle, 8 back, 16 forward) to `Buttons`.
pub fn buttonsFromDom(mask: u32) Buttons {
    return .{ .primary = mask & 1 != 0, .secondary = mask & 2 != 0, .middle = mask & 4 != 0, .x1 = mask & 8 != 0, .x2 = mask & 16 != 0 };
}

/// The shim's pointer-type code (0 mouse, 1 touch, 2 pen, anything else unknown) to `PointerKind`.
pub fn kindFromWeb(code: u32) PointerKind {
    return switch (code) {
        0 => .mouse,
        1 => .touch,
        2 => .pen,
        else => .unknown,
    };
}

/// A `PointerEvent` from the shim's raw arguments (`wgz_web_pointer`): phase code (a `PointerPhase` value other than
/// `wheel`; anything else is a move), DOM `pointerId`, type code, canvas position, DOM `button`/`buttons`, `pressure` and
/// `timeStamp`. `in_contact` is true for `down` and for a move, enter or leave with a button down, except that a pen is in contact only while
/// its tip (primary) is down, as on Windows (a barrel button pressed while hovering is a DOM pointerdown, not contact); pressure
/// is the DOM value for pens and 1 while in contact (0 otherwise) for other devices, as on Windows.
pub fn pointerEventFromWeb(phase: u32, id: i32, kind: u32, x: f64, y: f64, button: i32, buttons: u32, pressure: f32, time_ms: f64) PointerEvent {
    const ph: PointerPhase = switch (std.enums.fromInt(PointerPhase, phase) orelse .move) {
        .wheel => .move, // wheels have their own export
        else => |p| p,
    };
    const b = buttonsFromDom(buttons);
    const k = kindFromWeb(kind);
    const held = switch (ph) {
        .down, .move, .enter, .leave => if (k == .pen) b.primary else ph == .down or b.any(),
        else => false,
    };
    return .{
        .id = @intCast(@max(id, 0)),
        .kind = k,
        .phase = ph,
        .x = @floatCast(x),
        .y = @floatCast(y),
        .buttons = b,
        .button = buttonFromDom(button),
        .in_contact = held,
        .pressure = if (k == .pen) std.math.clamp(pressure, 0, 1) else if (held) 1.0 else 0.0,
        .time_ms = timeFromWeb(time_ms),
    };
}

/// A wheel `PointerEvent` from the shim's raw arguments (`wgz_web_wheel`): canvas position, deltas already in notches with the
/// Win32 sign, DOM `buttons` and `timeStamp`, and last the `WheelUnit` ordinal (DOM `deltaMode` pixel is `smooth`; anything
/// else, an unknown ordinal too, is `notch`). The unit comes last so a stale shim paired with a newer wasm shifts no
/// earlier argument (the unit reads as absent, a `notch`). The wheel is the mouse (`legacy_mouse_id`).
pub fn wheelEventFromWeb(x: f64, y: f64, dx: f64, dy: f64, buttons: u32, time_ms: f64, unit: u32) PointerEvent {
    const b = buttonsFromDom(buttons);
    return .{
        .id = legacy_mouse_id,
        .kind = .mouse,
        .phase = .wheel,
        .x = @floatCast(x),
        .y = @floatCast(y),
        .buttons = b,
        .in_contact = b.any(),
        .pressure = if (b.any()) 1.0 else 0.0,
        .wheel_x = @floatCast(dx),
        .wheel_y = @floatCast(dy),
        .wheel_unit = if (unit == @backingInt(WheelUnit.smooth)) .smooth else .notch,
        .time_ms = timeFromWeb(time_ms),
    };
}

/// UI scale for a Windows DPI value (96 is 1.0).
pub fn scaleFromDpi(dpi: u32) f32 {
    return @as(f32, @floatFromInt(dpi)) / 96.0;
}

/// `Metrics` from a canvas size and `devicePixelRatio`; a non-finite or non-positive ratio becomes 1.
pub fn metricsFromWeb(width: u32, height: u32, dpr: f64) Metrics {
    const ok = std.math.isFinite(dpr) and dpr > 0;
    return .{ .width = width, .height = height, .scale = if (ok) @floatCast(dpr) else 1.0 };
}

// ---------------------------------------------------------------- text

/// True for the codepoints that may reach `InputEvent.text`: Unicode scalar values that are not
/// control characters (below 0x20, 0x7F, 0x80-0x9F).
pub fn isTextCodepoint(cp: u32) bool {
    if (cp < 0x20 or (cp >= 0x7F and cp <= 0x9F)) return false;
    return cp <= 0x10FFFF and !(cp >= 0xD800 and cp <= 0xDFFF);
}

/// `KeyEvent.char` from the UTF-16 output of `ToUnicodeEx`: the one scalar when the output is exactly one text codepoint (a
/// BMP unit or a surrogate pair), else 0 (nothing, several characters, a control code, a lone surrogate).
pub fn charFromUtf16(units: []const u16) u21 {
    const cp: u21 = switch (units.len) {
        1 => units[0],
        2 => if (units[0] >= 0xD800 and units[0] <= 0xDBFF and units[1] >= 0xDC00 and units[1] <= 0xDFFF)
            0x10000 + ((@as(u21, units[0]) - 0xD800) << 10) + (units[1] - 0xDC00)
        else
            return 0,
        else => return 0,
    };
    return if (isTextCodepoint(cp)) cp else 0;
}

/// `KeyEvent.char` from `ToUnicodeEx`'s result `n` and buffer: a negative `n` is a dead key (0); otherwise `buf[0..n]`
/// through `charFromUtf16`. An `n` beyond the buffer is clamped.
pub fn charFromToUnicode(buf: []const u16, n: i32) u21 {
    if (n <= 0) return 0;
    return charFromUtf16(buf[0..@min(buf.len, @as(usize, @intCast(n)))]);
}

const vk_control = 0x11;
const vk_lcontrol = 0xA2;
const vk_rcontrol = 0xA3;
const vk_menu = 0x12;
const vk_lmenu = 0xA4;
const vk_rmenu = 0xA5;

fn anyDown(state: *const [256]u8, comptime idx: []const u8) bool {
    for (idx) |i| if (state[i] & 0x80 != 0) return true;
    return false;
}

/// True when a Win32 keyboard state has both Ctrl and Alt down (AltGr, or Ctrl+Alt on a layout without AltGr).
pub fn hasCtrlAlt(state: *const [256]u8) bool {
    return anyDown(state, &.{ vk_control, vk_lcontrol, vk_rcontrol }) and anyDown(state, &.{ vk_menu, vk_lmenu, vk_rmenu });
}

/// Edits a copy of the 256-byte Win32 keyboard state so `ToUnicodeEx` yields what the DOM's `key` would. Ctrl alone is
/// cleared (otherwise Ctrl+C gives U+0003, not `c`). Ctrl with Alt is AltGr and is kept, so the layout's AltGr
/// characters come out; `drop_altgr` clears both, for the retry on a layout with no AltGr level. Shift and the Caps Lock
/// toggle bit are left as they are.
pub fn prepareCharState(state: *[256]u8, drop_altgr: bool) void {
    const ctrl = anyDown(state, &.{ vk_control, vk_lcontrol, vk_rcontrol });
    const alt = anyDown(state, &.{ vk_menu, vk_lmenu, vk_rmenu });
    if (!ctrl or (alt and !drop_altgr)) return;
    for ([_]u8{ vk_control, vk_lcontrol, vk_rcontrol }) |i| state[i] = 0;
    if (alt) for ([_]u8{ vk_menu, vk_lmenu, vk_rmenu }) |i| {
        state[i] = 0;
    };
}

/// The fold of the `WM_CHAR`/`WM_SYSCHAR` stream: assembles UTF-16 code units, which the messages deliver one at a time, into
/// codepoints, carrying a high surrogate across calls. Unpaired surrogates are dropped, not replaced with U+FFFD. Reset it by
/// assigning `.{}` on focus loss (`WM_KILLFOCUS`), so half a pair never joins a unit typed after the focus returns. It does not
/// filter: pass what `push` returns through `isTextCodepoint` before treating it as text.
pub const Utf16Assembler = struct {
    high: u16 = 0,

    /// Feeds one code unit; returns the completed codepoint, or null while a pair is half-seen or the unit was dropped.
    /// A high surrogate not followed by a low one is dropped, and the follower is then processed normally.
    pub fn push(self: *Utf16Assembler, unit: u16) ?u21 {
        const pending = self.high;
        self.high = 0;
        if (unit >= 0xD800 and unit <= 0xDBFF) {
            self.high = unit;
            return null;
        }
        if (unit >= 0xDC00 and unit <= 0xDFFF) {
            if (pending == 0) return null;
            return 0x10000 + ((@as(u21, pending) - 0xD800) << 10) + (unit - 0xDC00);
        }
        return unit;
    }
};

test {
    // This module is its own test root (wgz's test binary runs only wgz's own tests), so it pulls in its files' tests.
    _ = sync;
    _ = @import("input_queue.zig");
}

test "pointer flag and change mappings" {
    try std.testing.expectEqual(PointerKind.touch, kindFromWin(2));
    try std.testing.expectEqual(PointerKind.mouse, kindFromWin(4));
    try std.testing.expectEqual(PointerKind.unknown, kindFromWin(1));
    const b = buttonsFromPointerFlags(pf.first | pf.third | pf.incontact);
    try std.testing.expect(b.primary and b.middle and !b.secondary and b.any());
    try std.testing.expect(!buttonsFromPointerFlags(pf.incontact).any());
    try std.testing.expectEqual(Button.secondary, buttonFromChange(4));
    try std.testing.expectEqual(Button.x2, buttonFromChange(9));
    try std.testing.expectEqual(Button.none, buttonFromChange(0));
    const m = buttonsFromMouseKeys(0x1 | 0x40 | 0x4); // L + X2 + shift
    try std.testing.expect(m.primary and m.x2 and !m.middle);
    try std.testing.expectEqual(@as(?PointerPhase, .down), phaseFromPointerMessage(wm.pointerdown));
    try std.testing.expectEqual(@as(?PointerPhase, null), phaseFromPointerMessage(0x0100));
}

test "phaseFromPointer: a canceled up is cancel, the flag changes no other phase" {
    try std.testing.expectEqual(@as(?PointerPhase, .cancel), phaseFromPointer(wm.pointerup, pf.canceled));
    try std.testing.expectEqual(@as(?PointerPhase, .up), phaseFromPointer(wm.pointerup, 0));
    try std.testing.expectEqual(@as(?PointerPhase, .move), phaseFromPointer(wm.pointerupdate, pf.canceled | pf.incontact));
    try std.testing.expectEqual(@as(?PointerPhase, .leave), phaseFromPointer(wm.pointerleave, pf.canceled));
    try std.testing.expectEqual(@as(?PointerPhase, .cancel), phaseFromPointer(wm.pointercapturechanged, 0));
    try std.testing.expectEqual(@as(?PointerPhase, null), phaseFromPointer(0x0100, pf.canceled));
}

test "keyFromScan: main block, rows and function keys" {
    const T = std.testing;
    try T.expectEqual(Key.escape, keyFromScan(0x01, false));
    try T.expectEqual(Key.digit1, keyFromScan(0x02, false));
    try T.expectEqual(Key.digit0, keyFromScan(0x0B, false));
    try T.expectEqual(Key.q, keyFromScan(0x10, false));
    try T.expectEqual(Key.a, keyFromScan(0x1E, false));
    try T.expectEqual(Key.z, keyFromScan(0x2C, false));
    try T.expectEqual(Key.m, keyFromScan(0x32, false));
    try T.expectEqual(Key.f1, keyFromScan(0x3B, false));
    try T.expectEqual(Key.f10, keyFromScan(0x44, false));
    try T.expectEqual(Key.f11, keyFromScan(0x57, false));
    try T.expectEqual(Key.f12, keyFromScan(0x58, false));
    try T.expectEqual(Key.space, keyFromScan(0x39, false));
    try T.expectEqual(Key.backslash, keyFromScan(0x2B, false));
    try T.expectEqual(Key.intl_backslash, keyFromScan(0x56, false));
    try T.expectEqual(Key.shift_left, keyFromScan(0x2A, false));
    try T.expectEqual(Key.shift_right, keyFromScan(0x36, false));
    try T.expectEqual(Key.control_left, keyFromScan(0x1D, false));
    try T.expectEqual(Key.alt_left, keyFromScan(0x38, false));
    try T.expectEqual(Key.caps_lock, keyFromScan(0x3A, false));
}

test "the JIS and ABNT keys: codes from Chromium's dom_code_data.inc and input-event-codes.h, ordinals after numpad_equal" {
    const T = std.testing;
    // Appended, so every earlier ordinal (and the web shim's index of every earlier key) stays where it was.
    try T.expectEqual(@backingInt(Key.numpad_equal) + 1, @backingInt(Key.intl_ro));
    try T.expectEqual(Key.intl_ro, keyFromScan(0x73, false));
    try T.expectEqual(Key.unidentified, keyFromScan(0x73, true));
    try T.expectEqual(Key.intl_ro, keyFromEvdev(89)); // KEY_RO, X11 keycode 97
    try T.expectEqual(@as(?u16, 89), evdevFromKey(.intl_ro));
    // Declaration order, Win32 scan code (never extended) and evdev code of the rest.
    const rest = [_]struct { Key, u8, u16 }{
        .{ .intl_yen, 0x7D, 124 }, // KEY_YEN
        .{ .convert, 0x79, 92 }, // KEY_HENKAN
        .{ .non_convert, 0x7B, 94 }, // KEY_MUHENKAN
        .{ .kana_mode, 0x70, 93 }, // KEY_KATAKANAHIRAGANA
        .{ .numpad_comma, 0x7E, 121 }, // KEY_KPCOMMA
    };
    for (rest, 1..) |r, i| {
        try T.expectEqual(@backingInt(Key.intl_ro) + i, @backingInt(r[0]));
        try T.expectEqual(r[0], keyFromScan(r[1], false));
        try T.expectEqual(Key.unidentified, keyFromScan(r[1], true));
        try T.expectEqual(r[0], keyFromEvdev(r[2]));
        try T.expectEqual(@as(?u16, r[2]), evdevFromKey(r[0]));
    }
}

test "browser_back, Android's Back: appended, with Chromium's codes (Win32 0xE06A, evdev KEY_BACK)" {
    const T = std.testing;
    try T.expectEqual(@backingInt(Key.numpad_comma) + 1, @backingInt(Key.browser_back));
    try T.expectEqual(Key.browser_back, keyFromScan(0x6A, true));
    try T.expectEqual(Key.unidentified, keyFromScan(0x6A, false));
    try T.expectEqual(Key.browser_back, keyFromVirtualKey(0xA6, 0xE06A)); // VK_BROWSER_BACK
    try T.expectEqual(Key.browser_back, keyFromEvdev(158)); // X11 keycode 166, XF86Back
    try T.expectEqual(@as(?u16, 158), evdevFromKey(.browser_back));
}

test "keyFromScan: extended flag separates the navigation cluster from the numpad" {
    const T = std.testing;
    const pairs = [_]struct { u8, Key, Key }{
        .{ 0x47, .numpad7, .home },
        .{ 0x48, .numpad8, .arrow_up },
        .{ 0x49, .numpad9, .page_up },
        .{ 0x4B, .numpad4, .arrow_left },
        .{ 0x4D, .numpad6, .arrow_right },
        .{ 0x4F, .numpad1, .end },
        .{ 0x50, .numpad2, .arrow_down },
        .{ 0x51, .numpad3, .page_down },
        .{ 0x52, .numpad0, .insert },
        .{ 0x53, .numpad_decimal, .delete },
        .{ 0x1C, .enter, .numpad_enter },
        .{ 0x35, .slash, .numpad_divide },
        .{ 0x1D, .control_left, .control_right },
        .{ 0x38, .alt_left, .alt_right },
        .{ 0x37, .numpad_multiply, .print_screen },
        .{ 0x45, .pause, .num_lock },
    };
    for (pairs) |p| {
        try T.expectEqual(p[1], keyFromScan(p[0], false));
        try T.expectEqual(p[2], keyFromScan(p[0], true));
    }
    try T.expectEqual(Key.numpad5, keyFromScan(0x4C, false));
    try T.expectEqual(Key.numpad_add, keyFromScan(0x4E, false));
    try T.expectEqual(Key.numpad_subtract, keyFromScan(0x4A, false));
    try T.expectEqual(Key.numpad_equal, keyFromScan(0x59, false));
    try T.expectEqual(Key.scroll_lock, keyFromScan(0x46, false));
    try T.expectEqual(Key.meta_left, keyFromScan(0x5B, true));
    try T.expectEqual(Key.meta_right, keyFromScan(0x5C, true));
    try T.expectEqual(Key.context_menu, keyFromScan(0x5D, true));
}

test "keyFromScan: every scan code decodes and unknown ones are unidentified" {
    const T = std.testing;
    try T.expectEqual(Key.unidentified, keyFromScan(0x00, false));
    try T.expectEqual(Key.unidentified, keyFromScan(0xFF, true));
    try T.expectEqual(Key.unidentified, keyFromScan(0x2A, true));
    // Every named non-modifier key but the web-only ones is reachable from some scan code.
    var seen: [256]bool = @splat(false);
    for (0..256) |i| for ([_]bool{ false, true }) |ext| {
        seen[@backingInt(keyFromScan(@intCast(i), ext))] = true;
    };
    for (std.enums.values(Key)) |k| try T.expect(k == .unidentified or seen[@backingInt(k)]);
}

test "keyFromEvdev: the table round-trips and unknown codes are unidentified" {
    const T = std.testing;
    try T.expectEqual(Key.escape, keyFromEvdev(1));
    try T.expectEqual(Key.a, keyFromEvdev(30)); // X11 keycode 38
    try T.expectEqual(Key.q, keyFromEvdev(16));
    try T.expectEqual(Key.digit0, keyFromEvdev(11));
    try T.expectEqual(Key.f10, keyFromEvdev(68));
    try T.expectEqual(Key.f11, keyFromEvdev(87));
    try T.expectEqual(Key.intl_backslash, keyFromEvdev(86));
    try T.expectEqual(Key.numpad_enter, keyFromEvdev(96));
    try T.expectEqual(Key.alt_right, keyFromEvdev(100));
    try T.expectEqual(Key.print_screen, keyFromEvdev(99));
    try T.expectEqual(Key.context_menu, keyFromEvdev(127));
    try T.expectEqual(Key.unidentified, keyFromEvdev(0));
    try T.expectEqual(Key.unidentified, keyFromEvdev(128));
    try T.expectEqual(Key.unidentified, keyFromEvdev(0xFFFF));
    try T.expectEqual(@as(?u16, null), evdevFromKey(.unidentified));
    // Every named key has a code that maps back to it, and no two keys share one.
    var named: usize = 0;
    for (std.enums.values(Key)) |k| {
        if (k == .unidentified) continue;
        try T.expectEqual(k, keyFromEvdev(evdevFromKey(k).?));
        named += 1;
    }
    var coded: usize = 0;
    for (0..256) |c| {
        if (keyFromEvdev(@intCast(c)) != .unidentified) coded += 1;
    }
    try T.expectEqual(named, coded);
}

test "fake shift, lParam fields, message phases and repeat" {
    const T = std.testing;
    try T.expect(isFakeShift(0x2A, true));
    try T.expect(isFakeShift(0x36, true));
    try T.expect(!isFakeShift(0x2A, false));
    try T.expect(!isFakeShift(0x1D, true));
    // scan 0x4B, extended, previous state down (repeat), repeat count 1.
    const l: isize = (1 << 24) | (0x4B << 16) | (1 << 30) | 1;
    try T.expectEqual(@as(u8, 0x4B), scanFromLParam(l));
    try T.expect(extendedFromLParam(l));
    try T.expect(!extendedFromLParam(0x4B << 16));
    try T.expect(isRepeat(.down, l));
    try T.expect(!isRepeat(.up, l)); // key-up always has bit 30 set
    try T.expect(!isRepeat(.down, 0x1E << 16));
    // Bit 31 (transition state) set, as on key-up, must not disturb the scan code.
    const up: isize = @bitCast(@as(usize, 0xC0000000) | (0x1E << 16) | 1);
    try T.expectEqual(@as(u8, 0x1E), scanFromLParam(up));
    try T.expectEqual(@as(?KeyPhase, .down), phaseFromKeyMessage(wm.keydown));
    try T.expectEqual(@as(?KeyPhase, .down), phaseFromKeyMessage(wm.syskeydown));
    try T.expectEqual(@as(?KeyPhase, .up), phaseFromKeyMessage(wm.keyup));
    try T.expectEqual(@as(?KeyPhase, .up), phaseFromKeyMessage(wm.syskeyup));
    try T.expectEqual(@as(?KeyPhase, null), phaseFromKeyMessage(wm.char));
}

test "keyFromVirtualKey and keyFromOrdinal" {
    const T = std.testing;
    try T.expectEqual(Key.a, keyFromVirtualKey('A', 0x1E));
    try T.expectEqual(Key.arrow_left, keyFromVirtualKey(0x25, 0xE04B));
    try T.expectEqual(Key.arrow_left, keyFromVirtualKey(0x25, 0x4B)); // MapVirtualKey omits the prefix on some systems
    try T.expectEqual(Key.numpad4, keyFromVirtualKey(0x64, 0x4B));
    try T.expectEqual(Key.delete, keyFromVirtualKey(0x2E, 0x53));
    try T.expectEqual(Key.numpad_divide, keyFromVirtualKey(0x6F, 0x35));
    try T.expectEqual(Key.unidentified, keyFromVirtualKey(0xFF, 0));
    for ([_]u32{ 0x20, 0x29, 0x2B, 0x2F, 0x5A, 0x5E, 0x6E, 0x70, 0x8F, 0x91, 0xA2, 0xA4, 0xA6 }) |vk| try T.expect(!isExtendedVirtualKey(vk));
    for ([_]u32{ 0x21, 0x28, 0x2C, 0x2E, 0x5B, 0x5D, 0x6F, 0x90, 0xA3, 0xA5 }) |vk| try T.expect(isExtendedVirtualKey(vk));
    try T.expectEqual(Key.a, keyFromOrdinal(@backingInt(Key.a)));
    const last = comptime std.enums.values(Key)[std.enums.values(Key).len - 1];
    try T.expectEqual(last, keyFromOrdinal(@backingInt(last)));
    try T.expectEqual(Key.unidentified, keyFromOrdinal(@as(u32, @backingInt(last)) + 1));
    try T.expectEqual(Key.unidentified, keyFromOrdinal(0xFFFF_FFFF));
}

test "Mods layout is the shim's packing and defaults are clear" {
    const T = std.testing;
    try T.expectEqual(@as(u8, 0), @as(u8, @bitCast(Mods{})));
    try T.expectEqual(@as(u8, 1), @as(u8, @bitCast(Mods{ .shift = true })));
    try T.expectEqual(@as(u8, 2), @as(u8, @bitCast(Mods{ .ctrl = true })));
    try T.expectEqual(@as(u8, 4), @as(u8, @bitCast(Mods{ .alt = true })));
    try T.expectEqual(@as(u8, 8), @as(u8, @bitCast(Mods{ .super = true })));
    try T.expectEqual(@as(u8, 16), @as(u8, @bitCast(Mods{ .caps = true })));
    const ev: KeyEvent = .{ .key = .a, .phase = .down };
    try T.expect(!ev.repeat and ev.time_ms == 0);
    const r: Rect = .{};
    try T.expectEqual(@as(f32, 0), r.width);
}

test "isTextCodepoint filters controls and non-scalars" {
    const T = std.testing;
    try T.expect(!isTextCodepoint(0));
    try T.expect(!isTextCodepoint('\n'));
    try T.expect(!isTextCodepoint(0x08));
    try T.expect(!isTextCodepoint(0x1F));
    try T.expect(isTextCodepoint(' '));
    try T.expect(isTextCodepoint('~'));
    try T.expect(!isTextCodepoint(0x7F));
    try T.expect(!isTextCodepoint(0x80));
    try T.expect(!isTextCodepoint(0x9F));
    try T.expect(isTextCodepoint(0xA0));
    try T.expect(isTextCodepoint(0xE9));
    try T.expect(!isTextCodepoint(0xD800));
    try T.expect(!isTextCodepoint(0xDFFF));
    try T.expect(isTextCodepoint(0xE000));
    try T.expect(isTextCodepoint(0x1F600));
    try T.expect(isTextCodepoint(0x10FFFF));
    try T.expect(!isTextCodepoint(0x110000));
}

test "Utf16Assembler pairs surrogates and drops lone ones" {
    const T = std.testing;
    var a: Utf16Assembler = .{};
    try T.expectEqual(@as(?u21, 'a'), a.push('a'));
    try T.expectEqual(@as(?u21, 0xE9), a.push(0xE9));
    // U+1F600 = D83D DE00
    try T.expectEqual(@as(?u21, null), a.push(0xD83D));
    try T.expectEqual(@as(?u21, 0x1F600), a.push(0xDE00));
    // U+10000 and U+10FFFF, the extremes.
    try T.expectEqual(@as(?u21, null), a.push(0xD800));
    try T.expectEqual(@as(?u21, 0x10000), a.push(0xDC00));
    try T.expectEqual(@as(?u21, null), a.push(0xDBFF));
    try T.expectEqual(@as(?u21, 0x10FFFF), a.push(0xDFFF));
    // A lone low surrogate is dropped, and does not poison what follows.
    try T.expectEqual(@as(?u21, null), a.push(0xDE00));
    try T.expectEqual(@as(?u21, 'b'), a.push('b'));
    // A lone high surrogate is dropped when something else follows, which is processed normally.
    try T.expectEqual(@as(?u21, null), a.push(0xD83D));
    try T.expectEqual(@as(?u21, 'c'), a.push('c'));
    try T.expectEqual(@as(?u21, null), a.push(0xDE00));
    // Two highs in a row: the first is dropped, the second pairs.
    try T.expectEqual(@as(?u21, null), a.push(0xD83D));
    try T.expectEqual(@as(?u21, null), a.push(0xD83D));
    try T.expectEqual(@as(?u21, 0x1F600), a.push(0xDE00));
    // A pair split by a non-surrogate does not combine.
    try T.expectEqual(@as(?u21, null), a.push(0xD83D));
    try T.expectEqual(@as(?u21, 'x'), a.push('x'));
    try T.expectEqual(@as(?u21, null), a.push(0xDE00));
}

test "keyEventFromWeb decodes the shim's raw arguments" {
    const T = std.testing;
    const down = keyEventFromWeb(@backingInt(Key.arrow_up), true, true, 0b10011, 1234.7, 0);
    try T.expectEqual(Key.arrow_up, down.key);
    try T.expectEqual(KeyPhase.down, down.phase);
    try T.expect(down.repeat);
    try T.expect(down.mods.shift and down.mods.ctrl and down.mods.caps and !down.mods.alt and !down.mods.super);
    try T.expectEqual(@as(u32, 1234), down.time_ms);
    // Key-up never repeats; reserved mod bits and out-of-range keys are discarded.
    const up = keyEventFromWeb(9999, false, true, 0xFF, 5, 0);
    try T.expectEqual(Key.unidentified, up.key);
    try T.expectEqual(KeyPhase.up, up.phase);
    try T.expect(!up.repeat);
    try T.expectEqual(@as(u8, 0x1F), @as(u8, @bitCast(up.mods)));
}

test "keyEventFromWeb carries the DOM key's codepoint, and only a text codepoint" {
    const T = std.testing;
    try T.expectEqual(@as(u21, 'a'), keyEventFromWeb(1, true, false, 0, 0, 'a').char);
    try T.expectEqual(@as(u21, 0xE9), keyEventFromWeb(1, false, false, 0, 0, 0xE9).char);
    try T.expectEqual(@as(u21, 0x1F600), keyEventFromWeb(1, true, false, 0, 0, 0x1F600).char);
    try T.expectEqual(@as(u21, ' '), keyEventFromWeb(1, true, false, 0, 0, ' ').char);
    for ([_]u32{ 0, 0x03, 0x0D, 0x7F, 0x85, 0xD800, 0x110000, 0xFFFFFFFF }) |bad| try T.expectEqual(@as(u21, 0), keyEventFromWeb(1, true, false, 0, 0, bad).char);
    // Source compatible: a KeyEvent built without it has none.
    const plain: KeyEvent = .{ .key = .a, .phase = .down };
    try T.expectEqual(@as(u21, 0), plain.char);
}

test "charFromUtf16 and charFromToUnicode read ToUnicodeEx output: one text scalar or nothing" {
    const T = std.testing;
    try T.expectEqual(@as(u21, 'a'), charFromUtf16(&.{'a'}));
    try T.expectEqual(@as(u21, 0x20AC), charFromUtf16(&.{0x20AC}));
    try T.expectEqual(@as(u21, 0x1F600), charFromUtf16(&.{ 0xD83D, 0xDE00 }));
    try T.expectEqual(@as(u21, 0), charFromUtf16(&.{}));
    try T.expectEqual(@as(u21, 0), charFromUtf16(&.{0x03})); // Ctrl+C as a control code
    try T.expectEqual(@as(u21, 0), charFromUtf16(&.{0xD83D})); // lone surrogate
    try T.expectEqual(@as(u21, 0), charFromUtf16(&.{ 'a', 'b' })); // not one scalar
    try T.expectEqual(@as(u21, 0), charFromUtf16(&.{ 0xDE00, 0xD83D }));
    try T.expectEqual(@as(u21, 0), charFromUtf16(&.{ 'a', 'b', 'c' }));
    const buf = [_]u16{ '^', ' ', 0, 0 };
    try T.expectEqual(@as(u21, 0), charFromToUnicode(&buf, -1)); // dead key
    try T.expectEqual(@as(u21, 0), charFromToUnicode(&buf, 0));
    try T.expectEqual(@as(u21, '^'), charFromToUnicode(&buf, 1));
    try T.expectEqual(@as(u21, 0), charFromToUnicode(&buf, 2)); // two characters
    try T.expectEqual(@as(u21, 0), charFromToUnicode(&buf, 99)); // clamped to the buffer, still more than one
}

test "prepareCharState: Ctrl alone is dropped, AltGr kept unless asked, Shift and Caps untouched" {
    const T = std.testing;
    var st: [256]u8 = @splat(0);
    st[0x10] = 0x80;
    st[0x14] = 0x01;
    st[0x11] = 0x80;
    st[0xA2] = 0x80;
    prepareCharState(&st, false);
    try T.expectEqual(@as(u8, 0), st[0x11] | st[0xA2] | st[0xA3]);
    try T.expect(st[0x10] == 0x80 and st[0x14] == 0x01);
    try T.expect(!hasCtrlAlt(&st));

    // Ctrl + Alt (AltGr) stays whole; dropping it clears both.
    st = @splat(0);
    st[0x11] = 0x80;
    st[0xA2] = 0x80;
    st[0x12] = 0x80;
    st[0xA5] = 0x80;
    prepareCharState(&st, false);
    try T.expect(hasCtrlAlt(&st));
    prepareCharState(&st, true);
    try T.expect(!hasCtrlAlt(&st));
    try T.expectEqual(@as(u8, 0), st[0x11] | st[0x12] | st[0xA2] | st[0xA5]);

    // Alt alone is left as it is.
    st = @splat(0);
    st[0x12] = 0x80;
    prepareCharState(&st, true);
    try T.expectEqual(@as(u8, 0x80), st[0x12]);
}

test "DOM button codes map to Button, with -1 and unknown as none" {
    const T = std.testing;
    try T.expectEqual(Button.primary, buttonFromDom(0));
    try T.expectEqual(Button.middle, buttonFromDom(1));
    try T.expectEqual(Button.secondary, buttonFromDom(2));
    try T.expectEqual(Button.x1, buttonFromDom(3));
    try T.expectEqual(Button.x2, buttonFromDom(4));
    try T.expectEqual(Button.none, buttonFromDom(-1));
    try T.expectEqual(Button.none, buttonFromDom(5));
}

test "DOM buttons bitmask maps bit by bit (1 primary, 2 secondary, 4 middle, 8 back, 16 forward)" {
    const T = std.testing;
    try T.expect(!buttonsFromDom(0).any());
    try T.expectEqual(Buttons{ .primary = true }, buttonsFromDom(1));
    try T.expectEqual(Buttons{ .secondary = true }, buttonsFromDom(2));
    try T.expectEqual(Buttons{ .middle = true }, buttonsFromDom(4));
    try T.expectEqual(Buttons{ .x1 = true }, buttonsFromDom(8));
    try T.expectEqual(Buttons{ .x2 = true }, buttonsFromDom(16));
    try T.expectEqual(Buttons{ .primary = true, .middle = true, .x2 = true }, buttonsFromDom(1 | 4 | 16));
    try T.expect(!buttonsFromDom(32).any());
}

test "kindFromWeb maps the shim's type codes" {
    const T = std.testing;
    try T.expectEqual(PointerKind.mouse, kindFromWeb(0));
    try T.expectEqual(PointerKind.touch, kindFromWeb(1));
    try T.expectEqual(PointerKind.pen, kindFromWeb(2));
    try T.expectEqual(PointerKind.unknown, kindFromWeb(3));
    try T.expectEqual(PointerKind.unknown, kindFromWeb(99));
}

test "pointerEventFromWeb: down, move, up and cancel" {
    const T = std.testing;
    const d = pointerEventFromWeb(0, 7, 0, 10.5, 20.25, 2, 2, 0.5, 1234.9);
    try T.expectEqual(PointerPhase.down, d.phase);
    try T.expectEqual(@as(u32, 7), d.id);
    try T.expectEqual(PointerKind.mouse, d.kind);
    try T.expectEqual(@as(f32, 10.5), d.x);
    try T.expectEqual(@as(f32, 20.25), d.y);
    try T.expectEqual(Button.secondary, d.button);
    try T.expectEqual(Buttons{ .secondary = true }, d.buttons);
    try T.expect(d.in_contact);
    try T.expectEqual(@as(f32, 1.0), d.pressure);
    try T.expectEqual(@as(u32, 1234), d.time_ms);

    // Hover: a move with no button is not in contact. A move with a button down is.
    const h = pointerEventFromWeb(1, 0, 0, 1, 2, -1, 0, 0, 0);
    try T.expectEqual(PointerPhase.move, h.phase);
    try T.expectEqual(Button.none, h.button);
    try T.expect(!h.in_contact);
    try T.expectEqual(@as(f32, 0), h.pressure);
    const m = pointerEventFromWeb(1, 0, 1, 1, 2, -1, 1, 0.3, 0);
    try T.expect(m.in_contact);
    try T.expectEqual(PointerKind.touch, m.kind);

    const u = pointerEventFromWeb(2, 0, 0, 1, 2, 0, 0, 0, 0);
    try T.expectEqual(PointerPhase.up, u.phase);
    try T.expect(!u.in_contact);
    try T.expectEqual(Button.primary, u.button);
    const c = pointerEventFromWeb(3, 0, 1, 1, 2, -1, 0, 0, 0);
    try T.expectEqual(PointerPhase.cancel, c.phase);
    try T.expect(!c.in_contact);
    try T.expectEqual(PointerPhase.move, pointerEventFromWeb(42, 0, 0, 0, 0, -1, 0, 0, 0).phase);
}

test "pointerEventFromWeb: enter and leave keep the pointer's state, as WM_POINTERENTER/LEAVE do" {
    const T = std.testing;
    const e = pointerEventFromWeb(@backingInt(PointerPhase.enter), 4, 0, 3, 4, -1, 0, 0, 55);
    try T.expectEqual(PointerPhase.enter, e.phase);
    try T.expectEqual(@as(u32, 4), e.id);
    try T.expectEqual(PointerKind.mouse, e.kind);
    try T.expectEqual(@as(f32, 3), e.x);
    try T.expectEqual(@as(f32, 4), e.y);
    try T.expectEqual(Button.none, e.button);
    try T.expect(!e.in_contact);
    try T.expectEqual(@as(f32, 0), e.pressure);
    try T.expectEqual(@as(u32, 55), e.time_ms);
    // Leaving with a button held (the drag left the canvas): still in contact.
    const l = pointerEventFromWeb(@backingInt(PointerPhase.leave), 4, 0, 3, 4, -1, 1, 0.5, 0);
    try T.expectEqual(PointerPhase.leave, l.phase);
    try T.expect(l.in_contact);
    try T.expectEqual(@as(f32, 1.0), l.pressure);
    // Touch and pen leave after their pointerup: buttons are 0, so not in contact.
    const t = pointerEventFromWeb(@backingInt(PointerPhase.leave), 9, 1, 3, 4, -1, 0, 0, 0);
    try T.expectEqual(PointerKind.touch, t.kind);
    try T.expect(!t.in_contact);
    try T.expect(!pointerEventFromWeb(@backingInt(PointerPhase.leave), 9, 2, 0, 0, -1, 0, 0, 0).in_contact);
    try T.expect(pointerEventFromWeb(@backingInt(PointerPhase.enter), 9, 2, 0, 0, -1, 1, 0.4, 0).in_contact);
    // The wheel phase is not a web pointer phase.
    try T.expectEqual(PointerPhase.move, pointerEventFromWeb(@backingInt(PointerPhase.wheel), 0, 0, 0, 0, -1, 0, 0, 0).phase);
}

test "pointerEventFromWeb: pen keeps its pressure; ids are non-negative" {
    const T = std.testing;
    const p = pointerEventFromWeb(1, 3, 2, 0, 0, -1, 1, 0.25, 0);
    try T.expectEqual(PointerKind.pen, p.kind);
    try T.expectEqual(@as(f32, 0.25), p.pressure);
    try T.expectEqual(@as(f32, 1.0), pointerEventFromWeb(1, 3, 2, 0, 0, -1, 1, 7, 0).pressure);
    try T.expectEqual(@as(u32, 0), pointerEventFromWeb(1, -5, 0, 0, 0, -1, 0, 0, 0).id);
    try T.expectEqual(@as(u32, 0x7FFF_FFFF), pointerEventFromWeb(1, 0x7FFF_FFFF, 0, 0, 0, -1, 0, 0, 0).id);
}

test "pointerEventFromWeb: a pen is in contact only while its tip (primary) is down, as on Windows" {
    const T = std.testing;
    // Barrel button pressed while hovering: the DOM fires pointerdown with buttons = 2, but the tip is not touching.
    try T.expect(!pointerEventFromWeb(0, 3, 2, 0, 0, 2, 2, 0, 0).in_contact);
    try T.expect(!pointerEventFromWeb(1, 3, 2, 0, 0, -1, 2, 0, 0).in_contact);
    try T.expect(pointerEventFromWeb(0, 3, 2, 0, 0, 0, 1, 0.4, 0).in_contact);
    try T.expect(pointerEventFromWeb(1, 3, 2, 0, 0, -1, 1 | 2, 0.4, 0).in_contact);
}

test "wheelEventFromWeb keeps position and notches on a wheel-phase mouse event" {
    const T = std.testing;
    const w = wheelEventFromWeb(30, 40, -0.5, 2, 4, 99.5, 0);
    try T.expectEqual(PointerPhase.wheel, w.phase);
    try T.expectEqual(PointerKind.mouse, w.kind);
    try T.expectEqual(legacy_mouse_id, w.id);
    try T.expectEqual(@as(f32, 30), w.x);
    try T.expectEqual(@as(f32, 40), w.y);
    try T.expectEqual(@as(f32, -0.5), w.wheel_x);
    try T.expectEqual(@as(f32, 2), w.wheel_y);
    try T.expectEqual(Buttons{ .middle = true }, w.buttons);
    try T.expect(w.in_contact);
    try T.expectEqual(@as(u32, 99), w.time_ms);
    try T.expect(!wheelEventFromWeb(0, 0, 0, 1, 0, 0, 0).in_contact);
    try T.expectEqual(WheelUnit.notch, w.wheel_unit);
}

test "wheelEventFromWeb carries the unit; an unknown ordinal is notch" {
    const T = std.testing;
    try T.expectEqual(WheelUnit.smooth, wheelEventFromWeb(0, 0, 0, 0.2, 0, 0, @backingInt(WheelUnit.smooth)).wheel_unit);
    try T.expectEqual(WheelUnit.notch, wheelEventFromWeb(0, 0, 0, 1, 0, 0, @backingInt(WheelUnit.notch)).wheel_unit);
    try T.expectEqual(WheelUnit.notch, wheelEventFromWeb(0, 0, 0, 1, 0, 0, 99).wheel_unit);
}

fn winWheel(delta: i16) WinWheel {
    return wheelFromWin(@as(usize, @as(u16, @bitCast(delta))) << 16 | 0x4);
}

test "wheelFromWin: whole multiples of 120 are notches, anything else smooth, with the sign" {
    const T = std.testing;
    try T.expectEqual(WinWheel{ .notches = 1, .unit = .notch }, winWheel(120));
    try T.expectEqual(WinWheel{ .notches = -2, .unit = .notch }, winWheel(-240));
    try T.expectEqual(WinWheel{ .notches = 0.5, .unit = .smooth }, winWheel(60));
    try T.expectEqual(WinWheel{ .notches = -0.25, .unit = .smooth }, winWheel(-30));
    try T.expectEqual(WheelUnit.smooth, winWheel(150).unit);
}

test "Metrics defaults keep earlier consumers source compatible" {
    const m: Metrics = .{ .width = 1, .height = 2 };
    try std.testing.expectEqual(@as(u32, 0), m.refresh_ns);
    try std.testing.expectEqual(@as(u32, 3), m.lines_per_notch);
    try std.testing.expectEqual(@as(u32, 3), m.chars_per_notch);
    try std.testing.expectEqual(WheelUnit.notch, (PointerEvent{ .id = 0, .kind = .mouse, .phase = .wheel, .x = 0, .y = 0 }).wheel_unit);
}

test "refreshNsFromRational is exact for fractional rates and unknown for unusable ones" {
    const T = std.testing;
    try T.expectEqual(@as(u32, 16_666_667), refreshNsFromRational(60, 1));
    try T.expectEqual(@as(u32, 16_683_333), refreshNsFromRational(60000, 1001)); // 59.94 Hz
    try T.expectEqual(@as(u32, 33_333_333), refreshNsFromRational(29_700_000, 990_000)); // what this machine's display reports
    try T.expectEqual(@as(u32, 6_944_444), refreshNsFromRational(144, 1));
    try T.expectEqual(@as(u32, 0), refreshNsFromRational(0, 1));
    try T.expectEqual(@as(u32, 0), refreshNsFromRational(60, 0));
    try T.expectEqual(@as(u32, 0), refreshNsFromRational(1, 2)); // 2 s
}

fn gdiName(comptime s: []const u8) [32]u16 {
    var d: [32]u16 = @splat(0);
    for (s, 0..) |c, i| d[i] = c;
    return d;
}

test "refreshNsForDevice picks the path of the named display and is unknown otherwise" {
    const T = std.testing;
    const paths = [_]DisplayPath{
        .{ .source_name = gdiName("\\\\.\\DISPLAY1"), .rate_num = 60000, .rate_den = 1001 },
        .{ .source_name = gdiName("\\\\.\\DISPLAY2"), .rate_num = 144, .rate_den = 1 },
        .{ .source_name = gdiName("\\\\.\\DISPLAY3"), .rate_num = 0, .rate_den = 0 },
    };
    try T.expectEqual(@as(u32, 16_683_333), refreshNsForDevice(&paths, gdiName("\\\\.\\DISPLAY1")));
    try T.expectEqual(@as(u32, 6_944_444), refreshNsForDevice(&paths, gdiName("\\\\.\\DISPLAY2")));
    try T.expectEqual(@as(u32, 0), refreshNsForDevice(&paths, gdiName("\\\\.\\DISPLAY3"))); // matched, rate unusable
    try T.expectEqual(@as(u32, 0), refreshNsForDevice(&paths, gdiName("\\\\.\\DISPLAY4"))); // no such path
    try T.expectEqual(@as(u32, 0), refreshNsForDevice(&paths, gdiName("\\\\.\\DISPLAY"))); // a prefix is not a match
    try T.expectEqual(@as(u32, 0), refreshNsForDevice(&.{}, gdiName("\\\\.\\DISPLAY1")));
}

test "refreshNsForDevice: clone mode (one source, several paths) takes the lowest refresh, ignoring unusable rates" {
    const T = std.testing;
    const paths = [_]DisplayPath{
        .{ .source_name = gdiName("\\\\.\\DISPLAY1"), .rate_num = 144, .rate_den = 1 },
        .{ .source_name = gdiName("\\\\.\\DISPLAY1"), .rate_num = 0, .rate_den = 0 },
        .{ .source_name = gdiName("\\\\.\\DISPLAY1"), .rate_num = 60, .rate_den = 1 },
        .{ .source_name = gdiName("\\\\.\\DISPLAY1"), .rate_num = 75, .rate_den = 1 },
    };
    try T.expectEqual(@as(u32, 16_666_667), refreshNsForDevice(&paths, gdiName("\\\\.\\DISPLAY1")));
    // Only unusable rates: unknown.
    try T.expectEqual(@as(u32, 0), refreshNsForDevice(paths[1..2], gdiName("\\\\.\\DISPLAY1")));
}

test "scaleFromDpi is dpi / 96" {
    try std.testing.expectEqual(@as(f32, 1.0), scaleFromDpi(96));
    try std.testing.expectEqual(@as(f32, 1.5), scaleFromDpi(144));
    try std.testing.expectEqual(@as(f32, 2.0), scaleFromDpi(192));
}

test "metricsFromWeb keeps a fractional devicePixelRatio and defaults a bad one to 1" {
    const T = std.testing;
    const m = metricsFromWeb(800, 600, 1.1);
    try T.expectEqual(@as(u32, 800), m.width);
    try T.expectEqual(@as(u32, 600), m.height);
    try T.expectEqual(@as(f32, 1.1), m.scale);
    try T.expectEqual(@as(f32, 0.9), metricsFromWeb(1, 1, 0.9).scale);
    try T.expectEqual(@as(f32, 1.0), metricsFromWeb(1, 1, 0).scale);
    try T.expectEqual(@as(f32, 1.0), metricsFromWeb(1, 1, std.math.nan(f64)).scale);
}

test "timeFromWeb wraps like a 32-bit tick count and rejects garbage" {
    const T = std.testing;
    try T.expectEqual(@as(u32, 0), timeFromWeb(0));
    try T.expectEqual(@as(u32, 41), timeFromWeb(41.9));
    try T.expectEqual(@as(u32, 5), timeFromWeb(4294967296.0 + 5.5));
    try T.expectEqual(@as(u32, 0), timeFromWeb(-1));
    try T.expectEqual(@as(u32, 0), timeFromWeb(std.math.nan(f64)));
    try T.expectEqual(@as(u32, 0), timeFromWeb(std.math.inf(f64)));
}

test "HeldKeys tracks presses and releases and drains what is left" {
    const T = std.testing;
    var h: HeldKeys = .{};
    try T.expectEqual(@as(?Key, null), h.drain());
    h.press(.shift_left);
    h.press(.a);
    h.press(.a);
    h.press(.numpad_equal); // second word
    h.press(.unidentified);
    h.track(.{ .key = .b, .phase = .down });
    h.track(.{ .key = .b, .phase = .up });
    h.release(.shift_left);
    h.release(.z); // never pressed
    try T.expectEqual(@as(?Key, .a), h.drain());
    try T.expectEqual(@as(?Key, .numpad_equal), h.drain());
    try T.expectEqual(@as(?Key, null), h.drain());
    h.press(.a);
    try T.expectEqual(@as(?Key, .a), h.drain());
}

test "Preedit.fromUtf8 keeps text and cursor, empty clears" {
    const T = std.testing;
    const p = Preedit.fromUtf8("にほ", .{ .start = 3, .end = 6 });
    try T.expectEqualStrings("にほ", p.text());
    try T.expectEqual(PreeditRange{ .start = 3, .end = 6 }, p.cursor.?);
    try T.expect(!p.isEmpty());
    const none = Preedit.fromUtf8("abc", null);
    try T.expectEqual(@as(?PreeditRange, null), none.cursor);
    const e = Preedit.fromUtf8("", .{ .start = 4, .end = 9 });
    try T.expect(e.isEmpty());
    try T.expectEqual(PreeditRange{ .start = 0, .end = 0 }, e.cursor.?);
    try T.expect((Preedit{}).isEmpty());
}

test "Preedit.fromUtf8 clamps and orders the cursor, truncates on a codepoint boundary, stops at invalid UTF-8" {
    const T = std.testing;
    const swapped = Preedit.fromUtf8("abcd", .{ .start = 3, .end = 1 });
    try T.expectEqual(PreeditRange{ .start = 1, .end = 3 }, swapped.cursor.?);
    const past = Preedit.fromUtf8("abcd", .{ .start = 2, .end = 99 });
    try T.expectEqual(PreeditRange{ .start = 2, .end = 4 }, past.cursor.?);

    var long: [300]u8 = undefined;
    for (0..100) |i| @memcpy(long[i * 3 ..][0..3], "\u{3042}");
    const t = Preedit.fromUtf8(&long, .{ .start = 297, .end = 300 });
    try T.expectEqual(@as(usize, 255), t.text().len); // 85 whole codepoints, never a split one
    try T.expect(std.unicode.utf8ValidateSlice(t.text()));
    try T.expectEqual(PreeditRange{ .start = 255, .end = 255 }, t.cursor.?);

    const bad = Preedit.fromUtf8("ab\xffcd", null);
    try T.expectEqualStrings("ab", bad.text());
    const cut = Preedit.fromUtf8("ab\xe3\x81", null); // a truncated sequence
    try T.expectEqualStrings("ab", cut.text());
    const overlong = Preedit.fromUtf8("ab\xc0\x80", null); // a well-formed length, an invalid codepoint
    try T.expectEqualStrings("ab", overlong.text());
}

test "Preedit.fromUtf16 converts text and maps cursor units to byte offsets" {
    const T = std.testing;
    // "a" U+1F600 (a surrogate pair) "に": UTF-16 units 0..4, UTF-8 bytes 1, 4, 3.
    const units = [_]u16{ 'a', 0xD83D, 0xDE00, 0x306B };
    const p = Preedit.fromUtf16(&units, .{ .start = 1, .end = 3 });
    try T.expectEqualStrings("a\u{1F600}に", p.text());
    try T.expectEqual(PreeditRange{ .start = 1, .end = 5 }, p.cursor.?);
    const end = Preedit.fromUtf16(&units, .{ .start = 4, .end = 4 });
    try T.expectEqual(PreeditRange{ .start = 8, .end = 8 }, end.cursor.?);
    try T.expectEqual(@as(?PreeditRange, null), Preedit.fromUtf16(&units, null).cursor);
    try T.expect(Preedit.fromUtf16(&.{}, .{ .start = 0, .end = 0 }).isEmpty());
}

test "Preedit.fromUtf16: a cursor index between the halves of a pair falls before the pair" {
    const T = std.testing;
    const units = [_]u16{ 'a', 0xD83D, 0xDE00, 'b' };
    try T.expectEqual(PreeditRange{ .start = 1, .end = 1 }, Preedit.fromUtf16(&units, .{ .start = 2, .end = 2 }).cursor.?);
    try T.expectEqual(PreeditRange{ .start = 0, .end = 1 }, Preedit.fromUtf16(&units, .{ .start = 0, .end = 2 }).cursor.?);
}

test "Preedit.fromUtf16 replaces lone surrogates and truncates" {
    const T = std.testing;
    const lone = [_]u16{ 0xD83D, 'x', 0xDE00 };
    try T.expectEqualStrings("\u{FFFD}x\u{FFFD}", Preedit.fromUtf16(&lone, null).text());
    const long: [200]u16 = @splat(0x306B); // 600 bytes
    const p = Preedit.fromUtf16(&long, .{ .start = 190, .end = 200 });
    try T.expectEqual(@as(usize, 255), p.text().len);
    try T.expectEqual(PreeditRange{ .start = 255, .end = 255 }, p.cursor.?);
}

test "imeTargetRange finds the clause being converted" {
    const T = std.testing;
    // ATTR_INPUT 0, ATTR_TARGET_CONVERTED 1, ATTR_CONVERTED 2, ATTR_TARGET_NOTCONVERTED 5.
    try T.expectEqual(PreeditRange{ .start = 1, .end = 3 }, imeTargetRange(&.{ 2, 1, 1, 2 }).?);
    try T.expectEqual(PreeditRange{ .start = 0, .end = 2 }, imeTargetRange(&.{ 5, 5, 0 }).?);
    try T.expectEqual(PreeditRange{ .start = 1, .end = 2 }, imeTargetRange(&.{ 0, 1 }).?);
    try T.expectEqual(@as(?PreeditRange, null), imeTargetRange(&.{ 0, 0, 0 }));
    try T.expectEqual(@as(?PreeditRange, null), imeTargetRange(&.{}));
}

test "preeditFromWeb: a byte cursor, none, and clamping" {
    const T = std.testing;
    const p = preeditFromWeb("にほ", 3, 6);
    try T.expectEqualStrings("にほ", p.text());
    try T.expectEqual(PreeditRange{ .start = 3, .end = 6 }, p.cursor.?);
    try T.expectEqual(@as(?PreeditRange, null), preeditFromWeb("a", 0xFFFFFFFF, 0xFFFFFFFF).cursor);
    try T.expectEqual(PreeditRange{ .start = 1, .end = 1 }, preeditFromWeb("a", 0xFFFF_FFF0, 7).cursor.?);
    try T.expect(preeditFromWeb("", 0xFFFFFFFF, 0xFFFFFFFF).isEmpty());
}

test "preedit events travel through the queue in order" {
    var q: EventQueue(8) = .{};
    try std.testing.expect(q.push(.{ .preedit = Preedit.fromUtf8("a", null) }));
    try std.testing.expect(q.push(.{ .preedit = .{} }));
    const first = q.pop().?;
    try std.testing.expectEqualStrings("a", first.preedit.text());
    try std.testing.expect(q.pop().?.preedit.isEmpty());
}
