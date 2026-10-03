//! Platform-neutral pointer input: the event types a window backend forwards and the thread-safe
//! queue the host or engine drains. Also holds the pure numeric mappings from Win32 constants, kept
//! here (not in the Windows-only file) so they are unit-tested on every host.
const std = @import("std");
const sync = @import("sync.zig");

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
    /// Platform timestamp in milliseconds.
    time_ms: u32 = 0,
};

/// Surface geometry. `dpi` is 96 at 100% scale.
pub const Metrics = struct {
    width: u32,
    height: u32,
    dpi: u32 = 96,

    /// UI scale factor (1.0 at 96 dpi).
    pub fn scale(self: Metrics) f32 {
        return @as(f32, @floatFromInt(self.dpi)) / 96.0;
    }
};

/// Everything a window backend forwards.
pub const InputEvent = union(enum) {
    pointer: PointerEvent,
    /// Client size or DPI changed.
    metrics: Metrics,
};

/// Thread-safe input queue: the window thread pushes, the host or engine drains.
pub const InputQueue = sync.BoundedQueue(InputEvent, 1024);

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

test "metrics scale" {
    const m: Metrics = .{ .width = 10, .height = 10, .dpi = 144 };
    try std.testing.expectEqual(@as(f32, 1.5), m.scale());
}
