//! Android pointer input (`docs/design/android.md`, "Input mapping"): an `AMotionEvent` as a plain record (`Motion`, which the
//! Android host reads through the NDK's accessors and which has a byte form for recording and tests), and `Translator`, which turns
//! records into wgz's `input.PointerEvent`s with the contact model Win32 and X11 share: `enter` before `down` and `leave` after
//! `up` (or `cancel`) for every contact, `down` on the first button and `up` on the last, other button changes as `move`s with
//! `button` set, and `wheel` in notches with the Win32 sign (positive = away from the user / right).
//!
//! Pure: no NDK call, so it is tested on every host.
//!
//! - Each pointer id is a wgz pointer id, except the mouse's, which is `input.legacy_mouse_id` as on X11.
//! - The tool type gives `kind`: a finger or a palm is `touch`, a stylus or eraser `pen`, a mouse `mouse`, any other tool
//!   `unknown`.
//! - A pointer the system cancels ends in `cancel` and `leave`: every one on `CANCEL`, the one a `POINTER_UP` or `UP` names when
//!   it carries `flag_canceled` (Android 13 and later, a palm the system rejected).
//! - Batched history samples become `move`s, oldest first, before the event's own.
//! - `AXIS_VSCROLL` and `AXIS_HSCROLL` are wheel notches (Android's signs are Win32's); a fraction makes the unit `smooth`.
//! - A pen's pressure passes through, clamped to 0..1; a finger in contact is 1 and a mouse with a button down is 1, the
//!   `PointerEvent.pressure` contract.
//! - Android leaves a hovering pen or mouse (`HOVER_EXIT`) just before it touches or presses (`DOWN`), and enters again
//!   (`HOVER_ENTER`) just after it lifts (`UP`). wgz keeps such a pointer entered: the `leave` is held until the end of the batch
//!   of events the host read together (`flush`), and dropped if the same pointer touches or enters again within it.
const std = @import("std");
const input = @import("wgz_input");

/// The most pointers one `Motion` holds (Android's `MAX_POINTERS`).
pub const max_pointers = 16;
/// The most history samples one `Motion` holds; the host keeps the newest when an event has more.
pub const max_history = 32;

/// `AMOTION_EVENT_ACTION_*`, the low byte of the action.
pub const Action = enum(u8) {
    down = 0,
    up = 1,
    move = 2,
    cancel = 3,
    outside = 4,
    pointer_down = 5,
    pointer_up = 6,
    hover_move = 7,
    scroll = 8,
    hover_enter = 9,
    hover_exit = 10,
    button_press = 11,
    button_release = 12,
    _,
};

/// `AMOTION_EVENT_FLAG_CANCELED`: the `pointer_up` or `up` ends a pointer the system cancelled (API 33 and later), such as a
/// palm it rejected, rather than one lifted.
pub const flag_canceled: u32 = 0x20;

/// `AMOTION_EVENT_TOOL_TYPE_*`.
pub const Tool = enum(u8) {
    unknown = 0,
    finger = 1,
    stylus = 2,
    mouse = 3,
    eraser = 4,
    palm = 5,
    _,

    /// The wgz pointer kind of the tool.
    pub fn kind(t: Tool) input.PointerKind {
        return switch (t) {
            .stylus, .eraser => .pen,
            .mouse => .mouse,
            .finger, .palm => .touch,
            else => .unknown,
        };
    }
};

/// `AMOTION_EVENT_BUTTON_*`, the bits of `AMotionEvent_getButtonState`.
pub const button_bits = struct {
    pub const primary: u32 = 1;
    pub const secondary: u32 = 2;
    pub const tertiary: u32 = 4;
    pub const back: u32 = 8;
    pub const forward: u32 = 16;
    pub const stylus_primary: u32 = 32;
    pub const stylus_secondary: u32 = 64;
};

/// Where a pointer was in one sample: window pixels and the pressure the device reported.
pub const Coords = struct { x: f32, y: f32, pressure: f32 };

/// One pointer of a `Motion`, as it is now.
pub const Pointer = struct {
    /// `AMotionEvent_getPointerId`: 0 to 31, stable while the pointer is down or hovering.
    id: u32,
    tool: Tool,
    at: Coords,
    /// `AMOTION_EVENT_AXIS_VSCROLL` and `HSCROLL` (`SCROLL` events only).
    vscroll: f32 = 0,
    hscroll: f32 = 0,
};

/// One `AMotionEvent`: what `Translator` needs of it.
pub const Motion = struct {
    /// `AMotionEvent_getAction`: the action in the low byte, the index of the pointer it concerns in the next.
    action: u32,
    /// `AMotionEvent_getButtonState`.
    buttons: u32 = 0,
    /// `AMotionEvent_getFlags`: `flag_canceled` is the one read.
    flags: u32 = 0,
    /// `AMotionEvent_getEventTime`, nanoseconds of `CLOCK_MONOTONIC`.
    time_ns: i64,
    pointer_count: u8,
    pointers: [max_pointers]Pointer = undefined,
    /// Samples batched into a move before the event's own, oldest first: each one's time and every pointer's place.
    history_count: u8 = 0,
    history_time_ns: [max_history]i64 = undefined,
    history: [max_history][max_pointers]Coords = undefined,

    /// The action, without the pointer index.
    pub fn kind(m: *const Motion) Action {
        return @fromBackingInt(@intCast(@as(u8, @truncate(m.action))));
    }

    /// The index of the pointer a `pointer_down` or `pointer_up` concerns (0 for the other actions).
    pub fn actionIndex(m: *const Motion) usize {
        return (m.action >> 8) & 0xff;
    }

    /// The pointers, as they are now.
    pub fn slice(m: *const Motion) []const Pointer {
        return m.pointers[0..m.pointer_count];
    }

    /// The record's byte form (`encode`) is at most this long.
    pub const max_bytes = header_bytes + max_pointers * pointer_bytes + max_history * (8 + max_pointers * 12);
    const header_bytes = 4 + 4 + 4 + 8 + 1 + 1;
    const pointer_bytes = 4 + 1 + 5 * 4;

    /// Writes the record as little-endian bytes into `buf` (`max_bytes` is always enough) and answers them: the action, buttons,
    /// flags, time, pointer and history counts, each pointer (id, tool, x, y, pressure, vscroll, hscroll), then each history sample (its
    /// time, then x, y and pressure per pointer). This is the form `HostWindow` logs when recording and tests replay.
    pub fn encode(m: *const Motion, buf: []u8) []const u8 {
        var w: Writer = .{ .buf = buf };
        w.int(u32, m.action);
        w.int(u32, m.buttons);
        w.int(u32, m.flags);
        w.int(i64, m.time_ns);
        w.int(u8, m.pointer_count);
        w.int(u8, m.history_count);
        for (m.slice()) |p| {
            w.int(u32, p.id);
            w.int(u8, @backingInt(p.tool));
            for ([_]f32{ p.at.x, p.at.y, p.at.pressure, p.vscroll, p.hscroll }) |f| w.int(u32, @bitCast(f));
        }
        for (0..m.history_count) |h| {
            w.int(i64, m.history_time_ns[h]);
            for (m.history[h][0..m.pointer_count]) |c| for ([_]f32{ c.x, c.y, c.pressure }) |f| w.int(u32, @bitCast(f));
        }
        return buf[0..w.at];
    }

    /// The record `encode` wrote, or null when `bytes` is not one.
    pub fn decode(bytes: []const u8) ?Motion {
        var r: Reader = .{ .bytes = bytes };
        var m: Motion = .{
            .action = r.int(u32) orelse return null,
            .buttons = r.int(u32) orelse return null,
            .flags = r.int(u32) orelse return null,
            .time_ns = r.int(i64) orelse return null,
            .pointer_count = r.int(u8) orelse return null,
            .history_count = r.int(u8) orelse return null,
        };
        if (m.pointer_count > max_pointers or m.history_count > max_history) return null;
        for (m.pointers[0..m.pointer_count]) |*p| {
            p.id = r.int(u32) orelse return null;
            p.tool = @fromBackingInt(@intCast(r.int(u8) orelse return null));
            p.at = .{ .x = r.float() orelse return null, .y = r.float() orelse return null, .pressure = r.float() orelse return null };
            p.vscroll = r.float() orelse return null;
            p.hscroll = r.float() orelse return null;
        }
        for (0..m.history_count) |h| {
            m.history_time_ns[h] = r.int(i64) orelse return null;
            for (m.history[h][0..m.pointer_count]) |*c| {
                c.* = .{ .x = r.float() orelse return null, .y = r.float() orelse return null, .pressure = r.float() orelse return null };
            }
        }
        return if (r.at == bytes.len) m else null;
    }
};

const Writer = struct {
    buf: []u8,
    at: usize = 0,

    fn int(w: *Writer, comptime I: type, v: I) void {
        std.mem.writeInt(I, w.buf[w.at..][0..@sizeOf(I)], v, .little);
        w.at += @sizeOf(I);
    }
};

const Reader = struct {
    bytes: []const u8,
    at: usize = 0,

    fn int(r: *Reader, comptime I: type) ?I {
        if (r.bytes.len - r.at < @sizeOf(I)) return null;
        defer r.at += @sizeOf(I);
        return std.mem.readInt(I, r.bytes[r.at..][0..@sizeOf(I)], .little);
    }

    fn float(r: *Reader) ?f32 {
        return @bitCast(r.int(u32) orelse return null);
    }
};

/// The slot that tracks the mouse; slots 0 to 31 are pointer ids.
const mouse_slot = 32;

/// A held `leave` (`Translator`): where and when the pointer left.
const Leave = struct { x: f32, y: f32, time_ms: u32 };

/// Turns `Motion`s into wgz pointer events, keeping what the contact model needs between them: which pointers are entered or in
/// contact, the mouse's buttons, and the leaves held to the end of a batch. One per input source the host reads (the activity's
/// input queue).
pub const Translator = struct {
    /// Bit n: slot n has had its `enter` and not its `leave`.
    entered: u64 = 0,
    /// The mouse's buttons as last reported.
    mouse_buttons: input.Buttons = .{},
    /// The `leave` held for each slot (`HOVER_EXIT`, or a pen or mouse's `UP`), until `flush` or the pointer's return.
    held: [mouse_slot + 1]?Leave = @splat(null),
    /// The kind each held slot is.
    held_kind: [mouse_slot + 1]input.PointerKind = @splat(.unknown),

    /// Translates one event into `sink.push(input.InputEvent)` calls, in order.
    pub fn translate(self: *Translator, m: *const Motion, sink: anytype) void {
        if (m.pointer_count == 0) return;
        const time = timeMs(m.time_ns);
        const index = @min(m.actionIndex(), m.pointer_count - 1);
        switch (m.kind()) {
            .down, .pointer_down => {
                const p = m.pointers[index];
                self.arrive(p, time, sink);
                if (p.tool == .mouse) {
                    self.mouseButtons(p, effectiveMouse(m, self.mouse_buttons), time, sink);
                } else {
                    var ev = contactEvent(p, p.at, .down, time, m.buttons);
                    ev.button = .primary;
                    push(sink, ev);
                }
            },
            .move => {
                for (0..m.history_count) |h| for (m.slice(), 0..) |p, i| {
                    self.moveOne(p, m.history[h][i], timeMs(m.history_time_ns[h]), m, sink);
                };
                for (m.slice()) |p| self.moveOne(p, p.at, time, m, sink);
            },
            .up, .pointer_up => {
                const p = m.pointers[index];
                if (m.flags & flag_canceled != 0) return self.cancelOne(p, time, sink);
                if (p.tool == .mouse) {
                    self.mouseButtons(p, buttonsOf(m.buttons), time, sink);
                    self.hold(p, time);
                    return;
                }
                var ev = contactEvent(p, p.at, .up, time, 0);
                ev.button = .primary;
                ev.buttons = .{};
                ev.in_contact = false;
                ev.pressure = 0;
                push(sink, ev);
                if (p.tool.kind() == .pen) self.hold(p, time) else self.depart(p, p.at, time, sink);
            },
            .cancel => for (m.slice()) |p| self.cancelOne(p, time, sink),
            .hover_enter => for (m.slice()) |p| self.arrive(p, time, sink),
            .hover_move => {
                for (0..m.history_count) |h| for (m.slice(), 0..) |p, i| {
                    self.hoverOne(p, m.history[h][i], timeMs(m.history_time_ns[h]), sink);
                };
                for (m.slice()) |p| self.hoverOne(p, p.at, time, sink);
            },
            .hover_exit => for (m.slice()) |p| self.hold(p, time),
            .scroll => {
                const p = m.pointers[0];
                var ev = event(p, p.at, .wheel, time);
                ev.wheel_y = p.vscroll;
                ev.wheel_x = p.hscroll;
                ev.wheel_unit = if (@round(p.vscroll) == p.vscroll and @round(p.hscroll) == p.hscroll) .notch else .smooth;
                push(sink, ev);
            },
            .button_press, .button_release => {
                const p = m.pointers[0];
                if (p.tool == .mouse) self.mouseButtons(p, buttonsOf(m.buttons), time, sink);
            },
            else => {},
        }
    }

    /// The system cancelled `p` (`cancel`, or a `pointer_up` or `up` with `flag_canceled`): `cancel`, then `leave`.
    fn cancelOne(self: *Translator, p: Pointer, time: u32, sink: anytype) void {
        var ev = contactEvent(p, p.at, .cancel, time, 0);
        ev.buttons = .{};
        ev.in_contact = false;
        ev.pressure = 0;
        push(sink, ev);
        if (p.tool == .mouse) self.mouse_buttons = .{};
        self.depart(p, p.at, time, sink);
    }

    /// Ends a batch: delivers every `leave` still held.
    pub fn flush(self: *Translator, sink: anytype) void {
        for (&self.held, 0..) |*h, s| if (h.*) |l| {
            h.* = null;
            self.entered &= ~bit(s);
            push(sink, .{ .id = idOfSlot(s), .kind = self.held_kind[s], .phase = .leave, .x = l.x, .y = l.y, .time_ms = l.time_ms });
        };
    }

    /// The pointer arrives (touches or starts hovering): a held leave is dropped (it never left), else it is entered once.
    fn arrive(self: *Translator, p: Pointer, time: u32, sink: anytype) void {
        const s = slotOf(p);
        if (self.held[s] != null) {
            self.held[s] = null;
            return;
        }
        if (self.entered & bit(s) != 0) return;
        self.entered |= bit(s);
        push(sink, event(p, p.at, .enter, time));
    }

    /// The pointer goes: its `leave` now, if it was entered.
    fn depart(self: *Translator, p: Pointer, at: Coords, time: u32, sink: anytype) void {
        const s = slotOf(p);
        self.held[s] = null;
        if (self.entered & bit(s) == 0) return;
        self.entered &= ~bit(s);
        push(sink, event(p, at, .leave, time));
    }

    /// The pointer may be about to come back: its `leave` waits for `flush`.
    fn hold(self: *Translator, p: Pointer, time: u32) void {
        const s = slotOf(p);
        if (self.entered & bit(s) == 0) return;
        self.held[s] = .{ .x = p.at.x, .y = p.at.y, .time_ms = time };
        self.held_kind[s] = p.tool.kind();
    }

    fn moveOne(self: *Translator, p: Pointer, at: Coords, time: u32, m: *const Motion, sink: anytype) void {
        if (p.tool == .mouse) {
            // A pressed mouse moves: buttons first (an injected drag reports none, so the press holds).
            self.mouseButtons(p, effectiveMouse(m, self.mouse_buttons), time, sink);
            var ev = event(p, at, .move, time);
            ev.buttons = self.mouse_buttons;
            ev.in_contact = self.mouse_buttons.any();
            ev.pressure = if (ev.in_contact) 1 else 0;
            push(sink, ev);
            return;
        }
        push(sink, contactEvent(p, at, .move, time, m.buttons));
    }

    fn hoverOne(self: *Translator, p: Pointer, at: Coords, time: u32, sink: anytype) void {
        self.arrive(p, time, sink);
        var ev = event(p, at, .move, time);
        if (p.tool == .mouse) ev.buttons = self.mouse_buttons;
        push(sink, ev);
    }

    /// The mouse's buttons become `now`: one event per button that changed, in button order, `down` for the first pressed and
    /// `up` for the last released, `move` with `button` set between.
    fn mouseButtons(self: *Translator, p: Pointer, now: input.Buttons, time: u32, sink: anytype) void {
        const order = [_]input.Button{ .primary, .secondary, .middle, .x1, .x2 };
        for (order, 0..) |b, i| {
            const mask: u8 = @as(u8, 1) << @intCast(i);
            const was = @as(u8, @bitCast(self.mouse_buttons)) & mask != 0;
            const is = @as(u8, @bitCast(now)) & mask != 0;
            if (was == is) continue;
            const before = self.mouse_buttons.any();
            var bits: u8 = @bitCast(self.mouse_buttons);
            bits ^= mask;
            self.mouse_buttons = @bitCast(bits);
            const after = self.mouse_buttons.any();
            var ev = event(p, p.at, if (!before and after) .down else if (before and !after) .up else .move, time);
            ev.button = b;
            ev.buttons = self.mouse_buttons;
            ev.in_contact = after;
            ev.pressure = if (after) 1 else 0;
            push(sink, ev);
        }
    }
};

/// An event of `p` at `at` with no contact.
fn event(p: Pointer, at: Coords, phase: input.PointerPhase, time: u32) input.PointerEvent {
    return .{ .id = idOf(p), .kind = p.tool.kind(), .phase = phase, .x = at.x, .y = at.y, .time_ms = time };
}

/// The mouse's buttons for a `DOWN` or a `MOVE` of a press: as reported, but a press that reports none (an injected one) is the
/// primary button, and keeps whatever was down.
fn effectiveMouse(m: *const Motion, held: input.Buttons) input.Buttons {
    const now = buttonsOf(m.buttons);
    if (now.any()) return now;
    return if (m.kind() == .down) .{ .primary = true } else held;
}

/// A touch or pen pointer in contact (`down`, `move`, and the base of `up` and `cancel`).
fn contactEvent(p: Pointer, at: Coords, phase: input.PointerPhase, time: u32, state: u32) input.PointerEvent {
    const is_pen = p.tool.kind() == .pen;
    return .{
        .id = idOf(p),
        .kind = p.tool.kind(),
        .phase = phase,
        .x = at.x,
        .y = at.y,
        .buttons = .{ .primary = true, .secondary = is_pen and state & (button_bits.stylus_primary | button_bits.secondary) != 0 },
        .in_contact = true,
        .pressure = if (is_pen) std.math.clamp(at.pressure, 0, 1) else 1,
        .time_ms = time,
    };
}

/// A mouse's `AMotionEvent_getButtonState` as wgz buttons (back and forward are `x1` and `x2`).
fn buttonsOf(state: u32) input.Buttons {
    return .{
        .primary = state & button_bits.primary != 0,
        .secondary = state & button_bits.secondary != 0,
        .middle = state & button_bits.tertiary != 0,
        .x1 = state & button_bits.back != 0,
        .x2 = state & button_bits.forward != 0,
    };
}

fn slotOf(p: Pointer) usize {
    return if (p.tool == .mouse) mouse_slot else p.id & 31;
}

fn idOf(p: Pointer) u32 {
    return if (p.tool == .mouse) input.legacy_mouse_id else p.id;
}

fn idOfSlot(s: usize) u32 {
    return if (s == mouse_slot) input.legacy_mouse_id else @intCast(s);
}

fn bit(s: usize) u64 {
    return @as(u64, 1) << @intCast(s);
}

/// Milliseconds of an Android event time, wrapped to 32 bits as the other platforms' are.
fn timeMs(ns: i64) u32 {
    return @truncate(@as(u64, @bitCast(@divTrunc(ns, 1_000_000))));
}

fn push(sink: anytype, ev: input.PointerEvent) void {
    sink.push(.{ .pointer = ev });
}

// ---------------------------------------------------------------- tests

const T = std.testing;

/// What a translation delivered, for the tests.
const Recorder = struct {
    events: [128]input.PointerEvent = undefined,
    len: usize = 0,

    fn push(r: *Recorder, ev: input.InputEvent) void {
        r.events[r.len] = ev.pointer;
        r.len += 1;
    }

    fn slice(r: *const Recorder) []const input.PointerEvent {
        return r.events[0..r.len];
    }

    /// The phases and ids delivered, as `<phase><id>` words (the mouse's id as 99), for comparing whole sequences.
    fn expectScript(r: *const Recorder, want: []const u8) !void {
        var buf: [1024]u8 = undefined;
        var w: std.Io.Writer = .fixed(&buf);
        for (r.slice(), 0..) |e, i| {
            if (i > 0) try w.writeByte(' ');
            try w.print("{t}{d}", .{ e.phase, if (e.id == input.legacy_mouse_id) 99 else e.id });
        }
        try T.expectEqualStrings(want, w.buffered());
    }
};

fn finger(id: u32, x: f32, y: f32) Pointer {
    return .{ .id = id, .tool = .finger, .at = .{ .x = x, .y = y, .pressure = 1 } };
}

fn motion(action: Action, index: u32, time_ms: i64, pointers: []const Pointer) Motion {
    var m: Motion = .{ .action = @backingInt(action) | index << 8, .time_ns = time_ms * 1_000_000, .pointer_count = @intCast(pointers.len) };
    @memcpy(m.pointers[0..pointers.len], pointers);
    return m;
}

test "a tap is enter, down, up, leave of one touch contact" {
    var t: Translator = .{};
    var r: Recorder = .{};
    t.translate(&motion(.down, 0, 1000, &.{finger(0, 540, 1200)}), &r);
    t.translate(&motion(.up, 0, 1050, &.{finger(0, 541, 1201)}), &r);
    t.flush(&r);
    try r.expectScript("enter0 down0 up0 leave0");
    const e = r.slice();
    try T.expectEqual(input.PointerKind.touch, e[0].kind);
    try T.expectEqual(@as(f32, 540), e[1].x);
    try T.expectEqual(@as(f32, 1200), e[1].y);
    try T.expect(e[1].in_contact and e[1].buttons.primary and e[1].button == .primary and e[1].pressure == 1);
    try T.expectEqual(@as(u32, 1000), e[1].time_ms);
    try T.expect(!e[2].in_contact and !e[2].buttons.any() and e[2].button == .primary);
    try T.expectEqual(@as(f32, 541), e[2].x);
    try T.expectEqual(@as(u32, 1050), e[3].time_ms);
}

test "two fingers: each pointer id is a contact of its own, pointer_down and pointer_up name theirs by index" {
    var t: Translator = .{};
    var r: Recorder = .{};
    t.translate(&motion(.down, 0, 0, &.{finger(0, 100, 100)}), &r);
    t.translate(&motion(.pointer_down, 1, 10, &.{ finger(0, 100, 100), finger(1, 300, 300) }), &r);
    t.translate(&motion(.move, 0, 20, &.{ finger(0, 110, 100), finger(1, 310, 300) }), &r);
    t.translate(&motion(.pointer_up, 0, 30, &.{ finger(0, 120, 100), finger(1, 320, 300) }), &r);
    t.translate(&motion(.move, 0, 40, &.{finger(1, 330, 300)}), &r);
    t.translate(&motion(.up, 0, 50, &.{finger(1, 340, 300)}), &r);
    try r.expectScript("enter0 down0 enter1 down1 move0 move1 up0 leave0 move1 up1 leave1");
    try T.expectEqual(@as(f32, 300), r.slice()[3].x);
    try T.expectEqual(@as(f32, 120), r.slice()[6].x);
}

test "batched history samples become moves, oldest first, before the event's own" {
    var t: Translator = .{};
    var r: Recorder = .{};
    var m = motion(.move, 0, 30, &.{ finger(0, 30, 0), finger(4, 30, 100) });
    m.history_count = 2;
    m.history_time_ns[0] = 10_000_000;
    m.history_time_ns[1] = 20_000_000;
    m.history[0][0] = .{ .x = 10, .y = 0, .pressure = 1 };
    m.history[0][1] = .{ .x = 10, .y = 100, .pressure = 1 };
    m.history[1][0] = .{ .x = 20, .y = 0, .pressure = 1 };
    m.history[1][1] = .{ .x = 20, .y = 100, .pressure = 1 };
    t.translate(&m, &r);
    try r.expectScript("move0 move4 move0 move4 move0 move4");
    for (r.slice(), 0..) |e, i| {
        const sample: f32 = @floatFromInt(i / 2 + 1);
        try T.expectEqual(sample * 10, e.x);
        try T.expectEqual(@as(u32, @intFromFloat(sample * 10)), e.time_ms);
        try T.expect(e.in_contact);
    }
}

test "batched hover samples become hover moves, oldest first, before the event's own" {
    var t: Translator = .{};
    var r: Recorder = .{};
    t.translate(&motion(.hover_enter, 0, 0, &.{pen(0, 0)}), &r);
    r.len = 0;
    var m = motion(.hover_move, 0, 30, &.{pen(30, 0)});
    m.history_count = 2;
    m.history_time_ns[0] = 10_000_000;
    m.history_time_ns[1] = 20_000_000;
    m.history[0][0] = .{ .x = 10, .y = 0, .pressure = 0 };
    m.history[1][0] = .{ .x = 20, .y = 0, .pressure = 0 };
    t.translate(&m, &r);
    try r.expectScript("move0 move0 move0");
    for (r.slice(), 1..) |e, sample| {
        try T.expectEqual(@as(f32, @floatFromInt(sample * 10)), e.x);
        try T.expectEqual(@as(u32, @intCast(sample * 10)), e.time_ms);
        try T.expect(!e.in_contact);
    }
}

test "cancel ends every pointer: cancel then leave" {
    var t: Translator = .{};
    var r: Recorder = .{};
    t.translate(&motion(.down, 0, 0, &.{finger(0, 1, 1)}), &r);
    t.translate(&motion(.pointer_down, 1, 0, &.{ finger(0, 1, 1), finger(1, 2, 2) }), &r);
    r.len = 0;
    t.translate(&motion(.cancel, 0, 5, &.{ finger(0, 1, 1), finger(1, 2, 2) }), &r);
    t.flush(&r);
    try r.expectScript("cancel0 leave0 cancel1 leave1");
    try T.expect(!r.slice()[0].in_contact);
}

test "a pointer the system cancels (FLAG_CANCELED on its pointer_up or up, a rejected palm) ends in cancel, not up" {
    var t: Translator = .{};
    var r: Recorder = .{};
    t.translate(&motion(.down, 0, 0, &.{finger(0, 1, 1)}), &r);
    t.translate(&motion(.pointer_down, 1, 0, &.{ finger(0, 1, 1), finger(1, 2, 2) }), &r);
    r.len = 0;
    var palm = motion(.pointer_up, 1, 5, &.{ finger(0, 1, 1), finger(1, 2, 2) });
    palm.flags = flag_canceled;
    t.translate(&palm, &r);
    var last = motion(.up, 0, 6, &.{finger(0, 1, 1)});
    last.flags = flag_canceled;
    t.translate(&last, &r);
    t.flush(&r);
    try r.expectScript("cancel1 leave1 cancel0 leave0");
    for (r.slice()) |e| try T.expect(!e.in_contact and !e.buttons.any() and e.button == .none);
    try T.expectEqual(@as(f32, 2), r.slice()[0].x);
}

fn pen(x: f32, pressure: f32) Pointer {
    return .{ .id = 0, .tool = .stylus, .at = .{ .x = x, .y = 0, .pressure = pressure } };
}

test "a pen hovers, touches and lifts as one entered pointer; its pressure passes through, clamped" {
    var t: Translator = .{};
    var r: Recorder = .{};
    t.translate(&motion(.hover_enter, 0, 0, &.{pen(1, 0)}), &r);
    t.translate(&motion(.hover_move, 0, 1, &.{pen(2, 0)}), &r);
    t.flush(&r);
    // Android leaves the hover just before the touch, and enters it again just after the lift.
    t.translate(&motion(.hover_exit, 0, 2, &.{pen(2, 0)}), &r);
    t.translate(&motion(.down, 0, 3, &.{pen(2, 0.25)}), &r);
    var barrel = motion(.move, 0, 4, &.{pen(3, 1.75)});
    barrel.buttons = button_bits.stylus_primary;
    t.translate(&barrel, &r);
    t.translate(&motion(.up, 0, 5, &.{pen(3, 0)}), &r);
    t.translate(&motion(.hover_enter, 0, 6, &.{pen(3, 0)}), &r);
    t.flush(&r);
    try r.expectScript("enter0 move0 down0 move0 up0");
    const e = r.slice();
    for (e) |ev| try T.expectEqual(input.PointerKind.pen, ev.kind);
    try T.expect(!e[1].in_contact and e[1].pressure == 0);
    try T.expectEqual(@as(f32, 0.25), e[2].pressure);
    try T.expectEqual(@as(f32, 1), e[3].pressure);
    try T.expect(e[3].buttons.primary and e[3].buttons.secondary);
    // Out of range: the exit's leave is delivered when the batch ends.
    t.translate(&motion(.hover_exit, 0, 7, &.{pen(4, 0)}), &r);
    try T.expectEqual(@as(usize, 5), r.len);
    t.flush(&r);
    try r.expectScript("enter0 move0 down0 move0 up0 leave0");
    try T.expectEqual(@as(f32, 4), r.slice()[5].x);
    try T.expectEqual(@as(u32, 7), r.slice()[5].time_ms);
}

test "a pen lifted out of range leaves when the batch ends; an eraser is a pen" {
    var t: Translator = .{};
    var r: Recorder = .{};
    var eraser = pen(9, 0.5);
    eraser.tool = .eraser;
    t.translate(&motion(.down, 0, 8, &.{eraser}), &r);
    t.translate(&motion(.up, 0, 9, &.{eraser}), &r);
    try r.expectScript("enter0 down0 up0");
    t.flush(&r);
    try r.expectScript("enter0 down0 up0 leave0");
    try T.expectEqual(input.PointerKind.pen, r.slice()[3].kind);
}

fn mouseMotion(action: Action, buttons: u32) Motion {
    var m = motion(action, 0, 0, &.{.{ .id = 0, .tool = .mouse, .at = .{ .x = 50, .y = 60, .pressure = 0 } }});
    m.buttons = buttons;
    return m;
}

test "the mouse: the legacy id, down on the first button, up on the last, button changes between as moves" {
    var t: Translator = .{};
    var r: Recorder = .{};
    // A click with the right button pressed and released while the left is held, as Android reports it.
    for ([_]Motion{
        mouseMotion(.hover_enter, 0),  mouseMotion(.hover_move, 0),     mouseMotion(.hover_exit, 0),
        mouseMotion(.down, 1),         mouseMotion(.button_press, 1),   mouseMotion(.move, 1),
        mouseMotion(.button_press, 3), mouseMotion(.button_release, 1), mouseMotion(.button_release, 0),
        mouseMotion(.up, 0),           mouseMotion(.hover_enter, 0),
    }) |m| t.translate(&m, &r);
    t.flush(&r);
    try r.expectScript("enter99 move99 down99 move99 move99 move99 up99");
    const e = r.slice();
    for (e) |x| try T.expectEqual(input.PointerKind.mouse, x.kind);
    try T.expectEqual(input.Button.primary, e[2].button);
    try T.expect(e[2].in_contact and e[2].pressure == 1);
    try T.expectEqual(input.Button.none, e[3].button);
    try T.expectEqual(input.Button.secondary, e[4].button);
    try T.expect(e[4].buttons.primary and e[4].buttons.secondary);
    try T.expectEqual(input.Button.secondary, e[5].button);
    try T.expectEqual(input.Button.primary, e[6].button);
    try T.expect(!e[6].in_contact and !e[6].buttons.any());
}

test "the mouse's middle, back and forward buttons" {
    var t: Translator = .{};
    var r: Recorder = .{};
    t.translate(&mouseMotion(.down, 4), &r);
    t.translate(&mouseMotion(.button_press, 4 | 8 | 16), &r);
    t.translate(&mouseMotion(.button_release, 0), &r);
    t.translate(&mouseMotion(.up, 0), &r);
    t.translate(&mouseMotion(.hover_exit, 0), &r);
    t.flush(&r);
    try r.expectScript("enter99 down99 move99 move99 move99 move99 up99 leave99");
    try T.expectEqual(input.Button.middle, r.slice()[1].button);
    try T.expectEqual(input.Button.x1, r.slice()[2].button);
    try T.expectEqual(input.Button.x2, r.slice()[3].button);
}

test "an injected mouse press reports no buttons: it is the primary one, held through its moves" {
    var t: Translator = .{};
    var r: Recorder = .{};
    t.translate(&mouseMotion(.down, 0), &r);
    t.translate(&mouseMotion(.move, 0), &r);
    t.translate(&mouseMotion(.up, 0), &r);
    t.flush(&r);
    try r.expectScript("enter99 down99 move99 up99 leave99");
    try T.expect(r.slice()[2].in_contact and r.slice()[2].buttons.primary);
}

test "a cancelled mouse press lets its buttons go" {
    var t: Translator = .{};
    var r: Recorder = .{};
    t.translate(&mouseMotion(.down, 1), &r);
    t.translate(&mouseMotion(.cancel, 1), &r);
    t.translate(&mouseMotion(.hover_move, 0), &r);
    try r.expectScript("enter99 down99 cancel99 leave99 enter99 move99");
    try T.expect(!r.slice()[5].buttons.any());
}

test "scroll axes are wheel notches with Win32's sign; a fraction is smooth" {
    var t: Translator = .{};
    var r: Recorder = .{};
    var p = Pointer{ .id = 0, .tool = .mouse, .at = .{ .x = 7, .y = 8, .pressure = 0 }, .vscroll = 1, .hscroll = -2 };
    t.translate(&motion(.scroll, 0, 0, &.{p}), &r);
    p.vscroll = -0.25;
    p.hscroll = 0;
    t.translate(&motion(.scroll, 0, 0, &.{p}), &r);
    try r.expectScript("wheel99 wheel99");
    const e = r.slice();
    try T.expectEqual(@as(f32, 1), e[0].wheel_y);
    try T.expectEqual(@as(f32, -2), e[0].wheel_x);
    try T.expectEqual(input.WheelUnit.notch, e[0].wheel_unit);
    try T.expectEqual(@as(f32, 7), e[0].x);
    try T.expectEqual(@as(f32, -0.25), e[1].wheel_y);
    try T.expectEqual(input.WheelUnit.smooth, e[1].wheel_unit);
}

test "tool kinds" {
    try T.expectEqual(input.PointerKind.touch, Tool.finger.kind());
    try T.expectEqual(input.PointerKind.touch, Tool.palm.kind());
    try T.expectEqual(input.PointerKind.pen, Tool.stylus.kind());
    try T.expectEqual(input.PointerKind.pen, Tool.eraser.kind());
    try T.expectEqual(input.PointerKind.mouse, Tool.mouse.kind());
    try T.expectEqual(input.PointerKind.unknown, Tool.unknown.kind());
    try T.expectEqual(input.PointerKind.unknown, @as(Tool, @fromBackingInt(@intCast(9))).kind());
}

test "an outside event and an event without pointers deliver nothing" {
    var t: Translator = .{};
    var r: Recorder = .{};
    t.translate(&motion(.outside, 0, 0, &.{finger(0, 1, 1)}), &r);
    t.translate(&motion(.move, 0, 0, &.{}), &r);
    try T.expectEqual(@as(usize, 0), r.len);
}

test "a record's bytes decode to the same record, and anything else is refused" {
    var m = motion(.move, 0, 123_456, &.{ finger(0, 1.5, 2.5), .{ .id = 3, .tool = .stylus, .at = .{ .x = 4, .y = 5, .pressure = 0.5 }, .vscroll = 1, .hscroll = -1 } });
    m.buttons = 32;
    m.flags = flag_canceled;
    m.history_count = 1;
    m.history_time_ns[0] = 99_000_000;
    m.history[0][0] = .{ .x = 1, .y = 2, .pressure = 1 };
    m.history[0][1] = .{ .x = 3, .y = 4, .pressure = 0.25 };
    var buf: [Motion.max_bytes]u8 = undefined;
    const bytes = m.encode(&buf);
    const back = Motion.decode(bytes).?;
    try T.expectEqual(m.action, back.action);
    try T.expectEqual(m.buttons, back.buttons);
    try T.expectEqual(m.flags, back.flags);
    try T.expectEqual(m.time_ns, back.time_ns);
    try T.expectEqualSlices(Pointer, m.slice(), back.slice());
    try T.expectEqual(m.history_time_ns[0], back.history_time_ns[0]);
    try T.expectEqualSlices(Coords, m.history[0][0..2], back.history[0][0..2]);
    try T.expect(Motion.decode(bytes[0 .. bytes.len - 1]) == null);
    var longer: [Motion.max_bytes + 1]u8 = undefined;
    @memcpy(longer[0..bytes.len], bytes);
    try T.expect(Motion.decode(longer[0 .. bytes.len + 1]) == null);
    var too_many = buf;
    too_many[20] = max_pointers + 1;
    try T.expect(Motion.decode(too_many[0..bytes.len]) == null);
    try T.expect(Motion.decode("") == null);
}

/// Replays records logged on the `a2-api35` emulator (`debug.wgz.record_input`), one hex record a line, each its own batch.
fn replay(comptime name: []const u8, r: *Recorder) !usize {
    var t: Translator = .{};
    var records: usize = 0;
    var lines = std.mem.tokenizeAny(u8, @embedFile("recorded/" ++ name ++ ".hex"), "\r\n");
    while (lines.next()) |line| {
        var buf: [Motion.max_bytes]u8 = undefined;
        const m = Motion.decode(try std.fmt.hexToBytes(&buf, line)) orelse return error.NotARecord;
        t.translate(&m, r);
        t.flush(r);
        records += 1;
    }
    return records;
}

test "recorded: adb shell input tap 300 800" {
    var r: Recorder = .{};
    _ = try replay("tap", &r);
    try r.expectScript("enter0 down0 up0 leave0");
    for (r.slice()) |e| {
        try T.expectEqual(input.PointerKind.touch, e.kind);
        try T.expectEqual(@as(f32, 300), e.x);
        try T.expectEqual(@as(f32, 800), e.y);
    }
}

test "recorded: adb shell input swipe 200 1000 800 1000 300, with batched history" {
    var r: Recorder = .{};
    const records = try replay("swipe", &r);
    const e = r.slice();
    // Move records hold one or two samples, so there are more moves than move records.
    try T.expect(e.len - 4 > records - 2);
    try T.expectEqual(input.PointerPhase.enter, e[0].phase);
    try T.expectEqual(input.PointerPhase.down, e[1].phase);
    try T.expectEqual(input.PointerPhase.up, e[e.len - 2].phase);
    try T.expectEqual(input.PointerPhase.leave, e[e.len - 1].phase);
    try T.expectEqual(@as(f32, 200), e[1].x);
    try T.expectEqual(@as(f32, 800), e[e.len - 2].x);
    for (e[2 .. e.len - 2], e[1 .. e.len - 3]) |move, before| {
        try T.expectEqual(input.PointerPhase.move, move.phase);
        try T.expect(move.in_contact);
        try T.expectEqual(@as(f32, 1000), move.y);
        try T.expect(move.x >= before.x and move.time_ms >= before.time_ms);
    }
}

test "recorded: two fingers through the emulator console's multi-touch events" {
    var r: Recorder = .{};
    _ = try replay("two_fingers", &r);
    try r.expectScript("enter0 down0 enter1 down1 move0 move1 move0 move1 move0 move1 up0 leave0 up1 leave1");
    const e = r.slice();
    for (e) |x| try T.expectEqual(input.PointerKind.touch, x.kind);
    try T.expectEqual(@as(f32, 300), @round(e[1].x));
    try T.expectEqual(@as(f32, 700), @round(e[3].x));
    try T.expectEqual(@as(f32, 180), @round(e[10].x));
    try T.expectEqual(@as(f32, 820), @round(e[12].x));
}

test "recorded: input mouse tap, mouse scroll and stylus tap" {
    var r: Recorder = .{};
    _ = try replay("mouse_scroll_stylus", &r);
    try r.expectScript("enter99 down99 up99 leave99 wheel99 enter0 down0 up0 leave0");
    const e = r.slice();
    try T.expectEqual(input.PointerKind.mouse, e[1].kind);
    try T.expect(e[1].buttons.primary and e[1].button == .primary);
    try T.expectEqual(@as(f32, 1), e[4].wheel_y);
    try T.expectEqual(@as(f32, -0.5), e[4].wheel_x);
    try T.expectEqual(input.WheelUnit.smooth, e[4].wheel_unit);
    try T.expectEqual(input.PointerKind.pen, e[6].kind);
    try T.expectEqual(@as(f32, 500), e[6].x);
}
