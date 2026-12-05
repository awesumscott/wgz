//! XInput 2.2 on the X11 wire: the one pointer path of the Linux backend (see `docs/design/linux-window.md`). Mouse, wheel,
//! touch and pen all arrive as XI2 events, which `Pointer` turns into `input.PointerEvent`s under the contract the Win32
//! and web backends meet: `enter` before `down` and `leave` after `up` for every contact, a `down` on the first button
//! and an `up` on the last, `wheel` in notches with the Win32 sign (positive = away from the user / right).
//!
//! Everything here but `Pointer.init` and `Pointer.refreshDevices` is a pure function of bytes, so it is tested without a
//! server; the server tests inject mouse and wheel input through XTEST.
const std = @import("std");
const Writer = std.Io.Writer;
const input = @import("../input.zig");
const x11 = @import("x11.zig");

/// What `Pointer.init` can fail with.
pub const Error = x11.Error || error{
    /// The server has no XInput extension, or one older than 2.2.
    MissingExtension,
};

/// The extension's name for `QueryExtension`.
pub const extension_name = "XInputExtension";

/// The XI2 version wgz asks for and needs: 2.2 is the first with touch.
pub const version_major: u16 = 2;
pub const version_minor: u16 = 2;

/// Whether a server that answers `XIQueryVersion` with `major`.`minor` has what wgz needs.
pub fn versionOk(major: u16, minor: u16) bool {
    return major > version_major or (major == version_major and minor >= version_minor);
}

/// XI2 event types (the `evtype` of a generic event, and the bit in an event mask).
pub const evtype = struct {
    pub const device_changed: u16 = 1;
    pub const button_press: u16 = 4;
    pub const button_release: u16 = 5;
    pub const motion: u16 = 6;
    pub const enter: u16 = 7;
    pub const leave: u16 = 8;
    pub const hierarchy_changed: u16 = 11;
    pub const touch_begin: u16 = 18;
    pub const touch_update: u16 = 19;
    pub const touch_end: u16 = 20;
};

/// Device ids that select several devices.
pub const all_devices: u16 = 0;
pub const all_master_devices: u16 = 1;

/// What a `Pointer` selects on its window (from the master devices) and on the root (from all devices).
const window_mask: u32 = bit(evtype.device_changed) | bit(evtype.button_press) | bit(evtype.button_release) | bit(evtype.motion) |
    bit(evtype.enter) | bit(evtype.leave) | bit(evtype.touch_begin) | bit(evtype.touch_update) | bit(evtype.touch_end);
const root_mask: u32 = bit(evtype.hierarchy_changed);

fn bit(n: u16) u32 {
    return @as(u32, 1) << @intCast(n);
}

/// `XIDeviceEvent.flags` and `XITouch*` flag bits.
const flag_pointer_emulated: u32 = 1 << 16;

// ---------------------------------------------------------------- requests

/// Encoders of the XI2 requests wgz uses; `opcode` is the extension's major opcode from `QueryExtension`.
pub const req = struct {
    /// `XIQueryVersion` (minor opcode 47).
    pub fn queryVersion(w: *Writer, opcode: u8, major: u16, minor: u16) x11.EncodeError!void {
        try w.writeAll(&.{ opcode, 47, 2, 0 });
        try w.writeInt(u16, major, .little);
        try w.writeInt(u16, minor, .little);
    }

    /// `XISelectEvents` (46) of the events in `mask` (bit n is event type n; types up to 31) for one device or device group.
    pub fn selectEvents(w: *Writer, opcode: u8, window: u32, device: u16, mask: u32) x11.EncodeError!void {
        try w.writeAll(&.{ opcode, 46, 5, 0 });
        try w.writeInt(u32, window, .little);
        try w.writeInt(u16, 1, .little); // one mask
        try w.writeInt(u16, 0, .little);
        try w.writeInt(u16, device, .little);
        try w.writeInt(u16, 1, .little); // its length in words
        try w.writeInt(u32, mask, .little);
    }

    /// `XIQueryDevice` (48).
    pub fn queryDevice(w: *Writer, opcode: u8, device: u16) x11.EncodeError!void {
        try w.writeAll(&.{ opcode, 48, 2, 0 });
        try w.writeInt(u16, device, .little);
        try w.writeInt(u16, 0, .little);
    }
};

// ---------------------------------------------------------------- devices

/// The most devices a `Table` remembers; events from others are those of a plain mouse.
pub const max_devices = 64;
/// The most scroll axes of one device a `Table` remembers.
pub const max_scrolls = 4;

/// What a device is, as far as pointer events are concerned.
pub const Class = enum {
    /// A mouse, touchpad or anything else that is not one of the others.
    mouse,
    /// A direct touch device (a touchscreen): its contacts are `touch` pointers.
    touch,
    /// A touchpad that reports contacts without a screen position: its touches are not pointer input.
    dependent_touch,
    /// A device with a pressure valuator (a graphics tablet's pen).
    pen,
};

/// A scroll axis: a valuator whose changes are scrolling.
pub const Scroll = struct {
    /// The valuator number.
    number: u16,
    vertical: bool,
    /// How far the valuator moves for one notch.
    increment: f64,
    /// The valuator's last value, null until it is known.
    last: ?f64,
};

/// A pressure valuator's range.
pub const Pressure = struct { number: u16, min: f64, max: f64 };

/// One device (`XIDeviceInfo`).
pub const Device = struct {
    id: u16 = 0,
    class: Class = .mouse,
    scrolls: [max_scrolls]Scroll = undefined,
    scroll_count: u8 = 0,
    pressure: ?Pressure = null,

    fn scrollAxes(self: *Device) []Scroll {
        return self.scrolls[0..self.scroll_count];
    }
};

/// The devices of a server, from `XIQueryDevice` of `all_devices`.
pub const Table = struct {
    items: [max_devices]Device = undefined,
    len: usize = 0,

    /// The device with `id`, or null for one that is not known.
    pub fn find(self: *Table, id: u16) ?*Device {
        for (self.items[0..self.len]) |*d| if (d.id == id) return d;
        return null;
    }

    /// Reads the reply `bytes` of `XIQueryDevice` (the whole packet) into this table, replacing it. `pressure_atom` is the
    /// atom of the label "Abs Pressure". Devices beyond `max_devices` and classes the reply is too short for are left out.
    pub fn parse(self: *Table, bytes: []const u8, pressure_atom: u32) void {
        self.len = 0;
        if (bytes.len < 32) return;
        const count = rd16(bytes, 8);
        var off: usize = 32;
        for (0..count) |_| {
            if (off + 12 > bytes.len) return;
            const name_len = rd16(bytes, off + 8);
            const n_classes = rd16(bytes, off + 6);
            var dev: Device = .{ .id = rd16(bytes, off) };
            off += 12 + pad4(name_len);
            var initial: [32]?f64 = @splat(null);
            var touch: ?Class = null;
            for (0..n_classes) |_| {
                if (off + 8 > bytes.len) return;
                const ty = rd16(bytes, off);
                const size = @as(usize, rd16(bytes, off + 2)) * 4;
                if (size < 8 or off + size > bytes.len) return;
                const c = bytes[off .. off + size];
                switch (ty) {
                    2 => if (size >= 40) { // valuator
                        const number = rd16(c, 6);
                        if (number < initial.len) initial[number] = fp3232(c, 28);
                        if (rd32(c, 8) == pressure_atom and pressure_atom != 0) dev.pressure = .{ .number = number, .min = fp3232(c, 12), .max = fp3232(c, 20) };
                    },
                    3 => if (size >= 24 and dev.scroll_count < max_scrolls) { // scroll
                        dev.scrolls[dev.scroll_count] = .{ .number = rd16(c, 6), .vertical = rd16(c, 8) == 1, .increment = fp3232(c, 16), .last = null };
                        dev.scroll_count += 1;
                    },
                    8 => touch = if (c[6] == 1) .touch else .dependent_touch, // touch
                    else => {},
                }
                off += size;
            }
            for (dev.scrollAxes()) |*s| if (s.number < initial.len) {
                s.last = initial[s.number];
            };
            dev.class = touch orelse if (dev.pressure != null) .pen else .mouse;
            if (self.len < max_devices) {
                self.items[self.len] = dev;
                self.len += 1;
            }
        }
    }
};

fn pad4(n: usize) usize {
    return (n + 3) & ~@as(usize, 3);
}

fn rd16(b: []const u8, off: usize) u16 {
    return std.mem.readInt(u16, b[off..][0..2], .little);
}

fn rd32(b: []const u8, off: usize) u32 {
    return std.mem.readInt(u32, b[off..][0..4], .little);
}

/// FP1616: a signed 16.16 fixed-point number.
fn fp1616(b: []const u8, off: usize) f32 {
    return @as(f32, @floatFromInt(std.mem.readInt(i32, b[off..][0..4], .little))) / 65536.0;
}

/// FP3232: a signed integer part and a 32-bit fraction.
fn fp3232(b: []const u8, off: usize) f64 {
    return @as(f64, @floatFromInt(std.mem.readInt(i32, b[off..][0..4], .little))) + @as(f64, @floatFromInt(rd32(b, off + 4))) / 4294967296.0;
}

// ---------------------------------------------------------------- events

/// Where the valuators of a device event are: its mask and its values.
const Valuators = struct {
    mask: []const u8,
    values: []const u8,

    /// Reads the layout of the device event `b` (at least 80 bytes); no valuators when it is too short for what it says.
    fn of(b: []const u8) Valuators {
        const mask_off = 80 + @as(usize, rd16(b, 48)) * 4;
        const values_off = mask_off + @as(usize, rd16(b, 50)) * 4;
        if (values_off > b.len) return .{ .mask = &.{}, .values = &.{} };
        return .{ .mask = b[mask_off..values_off], .values = b[values_off..] };
    }

    fn isSet(self: Valuators, n: usize) bool {
        return n / 8 < self.mask.len and self.mask[n / 8] >> @intCast(n % 8) & 1 != 0;
    }

    /// The value of valuator `n`, or null when the event carries none.
    fn get(self: Valuators, n: usize) ?f64 {
        if (!self.isSet(n)) return null;
        var index: usize = 0;
        for (self.mask[0 .. n / 8]) |byte| index += @popCount(byte);
        index += @popCount(self.mask[n / 8] & ((@as(u8, 1) << @intCast(n % 8)) - 1));
        if ((index + 1) * 8 > self.values.len) return null;
        return fp3232(self.values, index * 8);
    }

    /// Whether the event carries a valuator that is none of `scrolls`.
    fn hasOtherThan(self: Valuators, scrolls: []const Scroll) bool {
        for (self.mask, 0..) |byte, i| {
            var rest = byte;
            while (rest != 0) : (rest &= rest - 1) {
                const n = i * 8 + @ctz(rest);
                for (scrolls) |s| {
                    if (s.number == n) break;
                } else return true;
            }
        }
        return false;
    }
};

/// A pointer id for the pen of source device `source`; mouse ids are `input.legacy_mouse_id`, touch ids the server's.
fn penId(source: u16) u32 {
    return 0x4000_0000 | @as(u32, source);
}

/// A leave held back until the buttons that were down when it came are up.
const HeldLeave = struct { id: u32, kind: input.PointerKind, x: f32, y: f32, time: u32 };

/// Turns the XI2 events of one window into pointer events.
pub const Pointer = struct {
    /// The XInput extension's major opcode.
    opcode: u8,
    /// The window whose events these are.
    window: u32,
    pressure_atom: u32 = 0,
    table: Table = .{},
    /// The mouse or pen's buttons, as the events so far left them.
    buttons: input.Buttons = .{},
    /// The mouse or pen's last pressure, from its valuator.
    pressure: ?f32 = null,
    held_leave: ?HeldLeave = null,
    /// Whether the pointer is in the window, as the crossings so far say; null before the first.
    inside: ?bool = null,

    /// What `feed` found in an event besides pointer input.
    pub const Outcome = enum { handled, devices_changed };

    /// Checks the server's XInput version, selects the events on `window` (and the hierarchy's on the root) and reads the
    /// devices. `MissingExtension` when the server has no XI 2.2. Round trips; window thread.
    pub fn init(conn: *x11.Conn, window: u32) Error!Pointer {
        const ext = (try conn.queryExtension(extension_name)) orelse return error.MissingExtension;
        const v = try conn.awaitReply(try conn.request(req.queryVersion, .{ ext.major_opcode, version_major, version_minor }));
        const ok = versionOk(v.u16At(8), v.u16At(10));
        v.deinit();
        if (!ok) return error.MissingExtension;
        var atom: [1]u32 = undefined;
        try conn.internAtoms(&.{"Abs Pressure"}, &atom);
        var self: Pointer = .{ .opcode = ext.major_opcode, .window = window, .pressure_atom = atom[0] };
        _ = try conn.request(req.selectEvents, .{ self.opcode, window, all_master_devices, window_mask });
        _ = try conn.request(req.selectEvents, .{ self.opcode, conn.setup.root, all_devices, root_mask });
        try self.refreshDevices(conn);
        try conn.sync();
        return self;
    }

    /// Reads the devices again (after `devices_changed`).
    pub fn refreshDevices(self: *Pointer, conn: *x11.Conn) Error!void {
        const r = try conn.awaitReply(try conn.request(req.queryDevice, .{ self.opcode, all_devices }));
        defer r.deinit();
        self.table.parse(r.bytes, self.pressure_atom);
    }

    /// Handles the generic event `b` (a whole packet) of this extension: pointer events go to `q`.
    pub fn feed(self: *Pointer, b: []const u8, q: *input.InputQueue) Outcome {
        if (b.len < 10) return .handled;
        const ty = rd16(b, 8);
        switch (ty) {
            evtype.device_changed, evtype.hierarchy_changed => return .devices_changed,
            evtype.button_press, evtype.button_release, evtype.motion => if (b.len >= 80 and rd32(b, 24) == self.window) self.mouseEvent(ty, b, q),
            evtype.enter, evtype.leave => if (b.len >= 52 and rd32(b, 24) == self.window) self.crossing(ty, b, q),
            evtype.touch_begin, evtype.touch_update, evtype.touch_end => if (b.len >= 80 and rd32(b, 24) == self.window) self.touchEvent(ty, b, q),
            else => {},
        }
        return .handled;
    }

    fn push(q: *input.InputQueue, ev: input.PointerEvent) void {
        _ = q.push(.{ .pointer = ev });
    }

    /// The pointer id and kind a mouse-like source device is.
    fn identity(self: *Pointer, source: u16) struct { id: u32, kind: input.PointerKind } {
        const dev = self.table.find(source) orelse return .{ .id = input.legacy_mouse_id, .kind = .mouse };
        return if (dev.class == .pen) .{ .id = penId(source), .kind = .pen } else .{ .id = input.legacy_mouse_id, .kind = .mouse };
    }

    /// A mouse-like event in its current state (`button`'s change already applied to `self.buttons`).
    fn mouseLike(self: *Pointer, who: anytype, phase: input.PointerPhase, x: f32, y: f32, button: input.Button, time: u32) input.PointerEvent {
        const in_contact = self.buttons.any();
        return .{
            .id = who.id,
            .kind = who.kind,
            .phase = phase,
            .x = x,
            .y = y,
            .buttons = self.buttons,
            .button = button,
            .in_contact = in_contact,
            .pressure = if (who.kind == .pen) (self.pressure orelse @as(f32, if (in_contact) 1 else 0)) else @as(f32, if (in_contact) 1 else 0),
            .time_ms = time,
        };
    }

    fn mouseEvent(self: *Pointer, ty: u16, b: []const u8, q: *input.InputQueue) void {
        const source = rd16(b, 52);
        const dev = self.table.find(source);
        if (dev) |d| if (d.class == .touch or d.class == .dependent_touch) return; // a touch device's pointer is emulation
        if (rd32(b, 56) & flag_pointer_emulated != 0) return; // scroll buttons of a device that has scroll axes
        const who = self.identity(source);
        const x = fp1616(b, 40);
        const y = fp1616(b, 44);
        const time = rd32(b, 12);
        const vals = Valuators.of(b);
        if (dev) |d| if (d.pressure) |p| if (vals.get(p.number)) |v| {
            self.pressure = if (p.max > p.min) @floatCast(std.math.clamp((v - p.min) / (p.max - p.min), 0, 1)) else null;
        };
        switch (ty) {
            evtype.motion => {
                var wheel_x: f32 = 0;
                var wheel_y: f32 = 0;
                var scrolls: []const Scroll = &.{};
                if (dev) |d| {
                    scrolls = d.scrollAxes();
                    for (d.scrollAxes()) |*s| {
                        const v = vals.get(s.number) orelse continue;
                        const before = s.last;
                        s.last = v;
                        if (before == null or s.increment == 0) continue;
                        const notches: f32 = @floatCast((v - before.?) / s.increment);
                        if (s.vertical) wheel_y -= notches else wheel_x += notches;
                    }
                }
                if (scrolls.len == 0 or vals.mask.len == 0 or vals.hasOtherThan(scrolls)) push(q, self.mouseLike(who, .move, x, y, .none, time));
                if (wheel_x != 0 or wheel_y != 0) {
                    var ev = self.mouseLike(.{ .id = input.legacy_mouse_id, .kind = input.PointerKind.mouse }, .wheel, x, y, .none, time);
                    ev.wheel_x = wheel_x;
                    ev.wheel_y = wheel_y;
                    push(q, ev);
                }
            },
            else => {
                const press = ty == evtype.button_press;
                const number = rd32(b, 16);
                if (number >= 4 and number <= 7) {
                    // A server gives a device without scroll axes (XTEST's, an old mouse) wheel buttons: one notch a press.
                    if (!press) return;
                    var ev = self.mouseLike(.{ .id = input.legacy_mouse_id, .kind = input.PointerKind.mouse }, .wheel, x, y, .none, time);
                    switch (number) {
                        4 => ev.wheel_y = 1,
                        5 => ev.wheel_y = -1,
                        6 => ev.wheel_x = -1,
                        else => ev.wheel_x = 1,
                    }
                    push(q, ev);
                    return;
                }
                const which: input.Button = switch (number) {
                    1 => .primary,
                    2 => .middle,
                    3 => .secondary,
                    8 => .x1,
                    9 => .x2,
                    else => return,
                };
                const was_any = self.buttons.any();
                switch (which) {
                    .primary => self.buttons.primary = press,
                    .middle => self.buttons.middle = press,
                    .secondary => self.buttons.secondary = press,
                    .x1 => self.buttons.x1 = press,
                    .x2 => self.buttons.x2 = press,
                    .none => {},
                }
                const phase: input.PointerPhase = if (press and !was_any) .down else if (!press and !self.buttons.any()) .up else .move;
                push(q, self.mouseLike(who, phase, x, y, which, time));
                if (phase == .up) if (self.held_leave) |h| {
                    self.held_leave = null;
                    self.inside = false;
                    push(q, self.mouseLike(.{ .id = h.id, .kind = h.kind }, .leave, h.x, h.y, .none, h.time));
                };
            },
        }
    }

    fn crossing(self: *Pointer, ty: u16, b: []const u8, q: *input.InputQueue) void {
        const source = rd16(b, 16);
        // Outside, the scroll axes go on counting for other windows: their next value here is a new start, not a delta.
        if (ty == evtype.enter) for (self.table.items[0..self.table.len]) |*d| for (d.scrollAxes()) |*s| {
            s.last = null;
        };
        if (self.table.find(source)) |d| if (d.class == .touch or d.class == .dependent_touch) return;
        const detail = b[19];
        if (detail == 1 or detail == 4) return; // NotifyVirtual, NotifyNonlinearVirtual: passing through, not entering
        const who = self.identity(source);
        const x = fp1616(b, 40);
        const y = fp1616(b, 44);
        const time = rd32(b, 12);
        if (ty == evtype.enter) {
            if (self.held_leave != null) {
                self.held_leave = null; // back inside before the button was let go: it never left
                return;
            }
            if (self.inside == true) return;
            self.inside = true;
            push(q, self.mouseLike(who, .enter, x, y, .none, time));
        } else if (self.inside == false) {
            return; // the up already reported the leave the server sends again at the ungrab
        } else if (self.buttons.any()) {
            // The button's grab keeps delivering to the window, so its `up` comes outside: the `leave` follows it.
            self.held_leave = .{ .id = who.id, .kind = who.kind, .x = x, .y = y, .time = time };
        } else {
            self.inside = false;
            push(q, self.mouseLike(who, .leave, x, y, .none, time));
        }
    }

    fn touchEvent(self: *Pointer, ty: u16, b: []const u8, q: *input.InputQueue) void {
        if (self.table.find(rd16(b, 52))) |d| if (d.class == .dependent_touch) return; // a touchpad is not a screen
        const id = rd32(b, 16) & 0x7fff_ffff;
        const x = fp1616(b, 40);
        const y = fp1616(b, 44);
        const time = rd32(b, 12);
        const down: input.Buttons = .{ .primary = true };
        var ev: input.PointerEvent = .{ .id = id, .kind = .touch, .phase = .move, .x = x, .y = y, .time_ms = time };
        switch (ty) {
            evtype.touch_begin => {
                ev.phase = .enter;
                push(q, ev);
                ev.phase = .down;
                ev.buttons = down;
                ev.button = .primary;
                ev.in_contact = true;
                ev.pressure = 1;
                push(q, ev);
            },
            evtype.touch_update => {
                ev.buttons = down;
                ev.in_contact = true;
                ev.pressure = 1;
                push(q, ev);
            },
            else => {
                ev.phase = .up;
                ev.button = .primary;
                push(q, ev);
                ev.phase = .leave;
                ev.button = .none;
                push(q, ev);
            },
        }
    }
};
