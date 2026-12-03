//! Tests of the XInput 2 pointer path: request encoders, device tables, and event decoding on bytes (the touch and scroll
//! valuator events are assembled to the protocol's layout, since no injector makes them on a headless server), then the
//! whole path against an Xvfb of the test's own with XTEST injecting a mouse.
const std = @import("std");
const input = @import("../input.zig");
const x11 = @import("x11.zig");
const xi2 = @import("x11_xi2.zig");
const xvfb = @import("xvfb.zig");
const win = @import("window.zig");
const x11_tests = @import("x11_tests.zig");
const T = std.testing;

const opcode: u8 = 131;
const window: u32 = 0x400001;
const no_auth = "/nonexistent/Xauthority";

// ---------------------------------------------------------------- encoders and versions

fn encode(comptime enc: anytype, args: anytype) ![]u8 {
    var w: std.Io.Writer.Allocating = .init(T.allocator);
    errdefer w.deinit();
    try @call(.auto, enc, .{&w.writer} ++ args);
    return w.toOwnedSlice();
}

test "QueryExtension names the extension, padded to a word" {
    const b = try encode(x11.req.queryExtension, .{"XInputExtension"});
    defer T.allocator.free(b);
    try T.expectEqualSlices(u8, &.{ 98, 0, 6, 0, 15, 0, 0, 0 }, b[0..8]);
    try T.expectEqualStrings("XInputExtension", b[8..23]);
    try T.expectEqual(@as(usize, 24), b.len);
}

test "XIQueryVersion, XISelectEvents and XIQueryDevice encode to the protocol's layout" {
    const v = try encode(xi2.req.queryVersion, .{ opcode, @as(u16, 2), @as(u16, 2) });
    defer T.allocator.free(v);
    try T.expectEqualSlices(u8, &.{ 131, 47, 2, 0, 2, 0, 2, 0 }, v);

    const s = try encode(xi2.req.selectEvents, .{ opcode, @as(u32, 0x1234), @as(u16, 1), @as(u32, 0x0070_01F0) });
    defer T.allocator.free(s);
    try T.expectEqualSlices(u8, &.{ 131, 46, 5, 0, 0x34, 0x12, 0, 0, 1, 0, 0, 0, 1, 0, 1, 0, 0xF0, 0x01, 0x70, 0 }, s);
    try T.expectEqual(@as(usize, 20), s.len);

    const q = try encode(xi2.req.queryDevice, .{ opcode, xi2.all_devices });
    defer T.allocator.free(q);
    try T.expectEqualSlices(u8, &.{ 131, 48, 2, 0, 0, 0, 0, 0 }, q);
}

test "XI 2.2 is the least version that will do" {
    try T.expect(!xi2.versionOk(1, 9));
    try T.expect(!xi2.versionOk(2, 0));
    try T.expect(!xi2.versionOk(2, 1));
    try T.expect(xi2.versionOk(2, 2));
    try T.expect(xi2.versionOk(2, 4));
    try T.expect(xi2.versionOk(3, 0));
}

// ---------------------------------------------------------------- byte builders

fn put16(b: []u8, off: usize, v: u16) void {
    std.mem.writeInt(u16, b[off..][0..2], v, .little);
}
fn put32(b: []u8, off: usize, v: u32) void {
    std.mem.writeInt(u32, b[off..][0..4], v, .little);
}
fn putFp1616(b: []u8, off: usize, v: f32) void {
    std.mem.writeInt(i32, b[off..][0..4], @intFromFloat(@floor(v * 65536.0)), .little);
}
fn putFp3232(b: []u8, off: usize, v: f64) void {
    const whole = @floor(v);
    std.mem.writeInt(i32, b[off..][0..4], @intFromFloat(whole), .little);
    put32(b, off + 4, @intFromFloat((v - whole) * 4294967296.0));
}

const Val = struct { number: u16, value: f64 };

const flags_emulated: u32 = 1 << 16;

/// An `XIDeviceEvent` generic event of type `ty` for `source`: `detail` is the button or touch id, `vals` the valuators in
/// ascending order.
fn deviceEvent(buf: *[512]u8, ty: u16, source: u16, detail: u32, flags: u32, x: f32, y: f32, vals: []const Val) []const u8 {
    @memset(buf, 0);
    const top: usize = if (vals.len > 0) vals[vals.len - 1].number else 0;
    const mask_words = top / 32 + 1;
    const mask_len = if (vals.len > 0) mask_words else 0;
    const total = 80 + mask_len * 4 + vals.len * 8;
    buf[0] = 35;
    buf[1] = opcode;
    put32(buf, 4, @intCast((total - 32) / 4));
    put16(buf, 8, ty);
    put16(buf, 10, 2); // the master pointer
    put32(buf, 12, 1000 + detail); // time
    put32(buf, 16, detail);
    put32(buf, 24, window);
    putFp1616(buf, 32, x + 100); // root coordinates
    putFp1616(buf, 36, y + 100);
    putFp1616(buf, 40, x);
    putFp1616(buf, 44, y);
    put16(buf, 50, @intCast(mask_len));
    put16(buf, 52, source);
    put32(buf, 56, flags);
    for (vals, 0..) |v, i| {
        buf[80 + v.number / 8] |= @as(u8, 1) << @intCast(v.number % 8);
        putFp3232(buf, 80 + mask_len * 4 + i * 8, v.value);
    }
    return buf[0..total];
}

/// An `XIEnterEvent` or `XILeaveEvent`.
fn crossingEvent(buf: *[512]u8, ty: u16, source: u16, detail: u8, x: f32, y: f32) []const u8 {
    @memset(buf, 0);
    buf[0] = 35;
    buf[1] = opcode;
    put32(buf, 4, 12);
    put16(buf, 8, ty);
    put16(buf, 10, 2);
    put32(buf, 12, 5000);
    put16(buf, 16, source);
    buf[19] = detail;
    put32(buf, 24, window);
    putFp1616(buf, 40, x);
    putFp1616(buf, 44, y);
    return buf[0..80];
}

const ClassSpec = union(enum) {
    valuator: struct { number: u16, label: u32 = 0, min: f64 = 0, max: f64 = 0, value: f64 = 0 },
    scroll: struct { number: u16, vertical: bool, increment: f64 },
    touch: u8,
    buttons,
};

const DeviceSpec = struct { id: u16, name: []const u8 = "dev", classes: []const ClassSpec };

/// The reply to `XIQueryDevice` describing `devices`.
fn queryReply(alloc: std.mem.Allocator, devices: []const DeviceSpec) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(alloc);
    try out.appendNTimes(alloc, 0, 32);
    out.items[0] = 1;
    put16(out.items, 8, @intCast(devices.len));
    for (devices) |d| {
        const at = out.items.len;
        try out.appendNTimes(alloc, 0, 12);
        put16(out.items, at, d.id);
        put16(out.items, at + 2, 3);
        put16(out.items, at + 6, @intCast(d.classes.len));
        put16(out.items, at + 8, @intCast(d.name.len));
        try out.appendSlice(alloc, d.name);
        try out.appendNTimes(alloc, 0, (4 - d.name.len % 4) % 4);
        for (d.classes) |c| {
            const cs = out.items.len;
            switch (c) {
                .valuator => |v| {
                    try out.appendNTimes(alloc, 0, 44);
                    put16(out.items, cs, 2);
                    put16(out.items, cs + 2, 11);
                    put16(out.items, cs + 4, d.id);
                    put16(out.items, cs + 6, v.number);
                    put32(out.items, cs + 8, v.label);
                    putFp3232(out.items, cs + 12, v.min);
                    putFp3232(out.items, cs + 20, v.max);
                    putFp3232(out.items, cs + 28, v.value);
                },
                .scroll => |s| {
                    try out.appendNTimes(alloc, 0, 24);
                    put16(out.items, cs, 3);
                    put16(out.items, cs + 2, 6);
                    put16(out.items, cs + 4, d.id);
                    put16(out.items, cs + 6, s.number);
                    put16(out.items, cs + 8, if (s.vertical) 1 else 2);
                    putFp3232(out.items, cs + 16, s.increment);
                },
                .touch => |mode| {
                    try out.appendNTimes(alloc, 0, 8);
                    put16(out.items, cs, 8);
                    put16(out.items, cs + 2, 2);
                    put16(out.items, cs + 4, d.id);
                    out.items[cs + 6] = mode;
                    out.items[cs + 7] = 10;
                },
                .buttons => {
                    try out.appendNTimes(alloc, 0, 16); // 3 buttons: a one-word state and three labels, then padding
                    put16(out.items, cs, 1);
                    put16(out.items, cs + 2, 4);
                    put16(out.items, cs + 4, d.id);
                    put16(out.items, cs + 6, 3);
                },
            }
        }
    }
    put32(out.items, 4, @intCast((out.items.len - 32) / 4));
    return out.toOwnedSlice(alloc);
}

const pressure_atom: u32 = 777;

const mouse_dev = 10;
const touchpad_dev = 11;
const screen_dev = 12;
const pen_dev = 13;
const dependent_dev = 14;

/// Devices of every class: a mouse with a wheel and a touchpad-like horizontal axis, a touchpad with fine scrolling, a
/// touchscreen, a pen and a dependent touch device.
fn sampleTable(table: *xi2.Table) !void {
    const reply = try queryReply(T.allocator, &.{
        .{ .id = mouse_dev, .classes = &.{ .buttons, .{ .valuator = .{ .number = 0 } }, .{ .valuator = .{ .number = 1 } } } },
        .{ .id = touchpad_dev, .name = "touchpad", .classes = &.{
            .{ .valuator = .{ .number = 0 } },
            .{ .valuator = .{ .number = 1 } },
            .{ .valuator = .{ .number = 2, .value = 1000 } },
            .{ .valuator = .{ .number = 3, .value = -40.5 } },
            .{ .scroll = .{ .number = 2, .vertical = true, .increment = 15 } },
            .{ .scroll = .{ .number = 3, .vertical = false, .increment = 15 } },
        } },
        .{ .id = screen_dev, .classes = &.{ .{ .valuator = .{ .number = 0 } }, .{ .touch = 1 } } },
        .{ .id = pen_dev, .classes = &.{ .{ .valuator = .{ .number = 0 } }, .{ .valuator = .{ .number = 1 } }, .{ .valuator = .{ .number = 2, .label = pressure_atom, .min = 0, .max = 2000 } } } },
        .{ .id = dependent_dev, .classes = &.{.{ .touch = 2 }} },
    });
    defer T.allocator.free(reply);
    table.parse(reply, pressure_atom);
}

/// A pointer over the sample table and a queue, on the heap (the queue is large).
const Bench = struct {
    p: xi2.Pointer,
    q: input.InputQueue = .{},
    buf: [512]u8 = undefined,

    fn create() !*Bench {
        const self = try T.allocator.create(Bench);
        self.* = .{ .p = .{ .opcode = opcode, .window = window, .pressure_atom = pressure_atom } };
        try sampleTable(&self.p.table);
        return self;
    }

    fn destroy(self: *Bench) void {
        T.allocator.destroy(self);
    }

    fn feed(self: *Bench, bytes: []const u8) xi2.Pointer.Outcome {
        return self.p.feed(bytes, &self.q);
    }

    fn motion(self: *Bench, source: u16, x: f32, y: f32, vals: []const Val) void {
        _ = self.feed(deviceEvent(&self.buf, xi2.evtype.motion, source, 0, 0, x, y, vals));
    }

    fn button(self: *Bench, press: bool, source: u16, n: u32, flags: u32, x: f32, y: f32) void {
        _ = self.feed(deviceEvent(&self.buf, if (press) xi2.evtype.button_press else xi2.evtype.button_release, source, n, flags, x, y, &.{}));
    }

    fn crossing(self: *Bench, enter: bool, source: u16, detail: u8, x: f32, y: f32) void {
        _ = self.feed(crossingEvent(&self.buf, if (enter) xi2.evtype.enter else xi2.evtype.leave, source, detail, x, y));
    }

    fn next(self: *Bench) !input.PointerEvent {
        const ev = self.q.pop() orelse return error.QueueEmpty;
        return ev.pointer;
    }

    fn expectEmpty(self: *Bench) !void {
        try T.expectEqual(@as(?input.InputEvent, null), self.q.pop());
    }
};

// ---------------------------------------------------------------- packets and device tables

test "a generic event is cut from the stream whole, with its extension and type" {
    var buf: [512]u8 = undefined;
    const bytes = deviceEvent(&buf, xi2.evtype.motion, mouse_dev, 0, 0, 1, 2, &.{ .{ .number = 0, .value = 1 }, .{ .number = 1, .value = 2 } });
    try T.expectEqual(@as(usize, 80 + 4 + 16), bytes.len);
    try T.expectEqual(@as(?usize, bytes.len), x11.packetLen(bytes));
    try T.expect(x11.parsePacket(bytes[0 .. bytes.len - 1]) == null);
    const g = x11.parsePacket(bytes).?.packet.event.generic;
    try T.expectEqual(opcode, g.extension);
    try T.expectEqual(xi2.evtype.motion, g.evtype);
    try T.expectEqualSlices(u8, bytes, g.bytes);
}

test "the device table classifies devices and reads their scroll axes and pressure range" {
    var table: xi2.Table = .{};
    try sampleTable(&table);
    try T.expectEqual(@as(usize, 5), table.len);
    try T.expectEqual(xi2.Class.mouse, table.find(mouse_dev).?.class);
    try T.expectEqual(xi2.Class.touch, table.find(screen_dev).?.class);
    try T.expectEqual(xi2.Class.dependent_touch, table.find(dependent_dev).?.class);
    const pen = table.find(pen_dev).?;
    try T.expectEqual(xi2.Class.pen, pen.class);
    try T.expectEqual(@as(f64, 2000), pen.pressure.?.max);
    const pad = table.find(touchpad_dev).?;
    try T.expectEqual(xi2.Class.mouse, pad.class);
    try T.expectEqual(@as(u8, 2), pad.scroll_count);
    try T.expect(pad.scrolls[0].vertical);
    try T.expectEqual(@as(f64, 15), pad.scrolls[0].increment);
    try T.expectEqual(@as(?f64, 1000), pad.scrolls[0].last);
    try T.expect(!pad.scrolls[1].vertical);
    try T.expectEqual(@as(?f64, -40.5), pad.scrolls[1].last);
    try T.expectEqual(@as(?*xi2.Device, null), table.find(99));
}

test "a device table over a truncated or empty reply keeps what is whole and never reads past it" {
    const reply = try queryReply(T.allocator, &.{
        .{ .id = 1, .classes = &.{.{ .touch = 1 }} },
        .{ .id = 2, .classes = &.{ .{ .valuator = .{ .number = 0 } }, .{ .scroll = .{ .number = 2, .vertical = true, .increment = 15 } } } },
    });
    defer T.allocator.free(reply);
    var table: xi2.Table = .{};
    var cut: usize = 0;
    while (cut <= reply.len) : (cut += 1) {
        table.parse(reply[0..cut], pressure_atom);
        try T.expect(table.len <= 2);
    }
    table.parse(reply, pressure_atom);
    try T.expectEqual(@as(usize, 2), table.len);
    // A class that says it is shorter than its header, or a device count with nothing behind it.
    const bad = try T.allocator.dupe(u8, reply);
    defer T.allocator.free(bad);
    put16(bad, 32 + 12 + 4 + 2, 0); // the first class's length: 0 words
    table.parse(bad, pressure_atom);
    try T.expectEqual(@as(usize, 0), table.len);
    // More devices than the table has room for.
    const many = try T.allocator.alloc(DeviceSpec, xi2.max_devices + 5);
    defer T.allocator.free(many);
    for (many, 0..) |*d, i| d.* = .{ .id = @intCast(i), .classes = &.{} };
    const big = try queryReply(T.allocator, many);
    defer T.allocator.free(big);
    table.parse(big, pressure_atom);
    try T.expectEqual(@as(usize, xi2.max_devices), table.len);
}

test "more scroll axes than the table keeps are left out, and a pressure atom of 0 is no pressure" {
    const reply = try queryReply(T.allocator, &.{.{ .id = 3, .classes = &.{
        .{ .valuator = .{ .number = 2, .label = 0, .max = 5 } },
        .{ .scroll = .{ .number = 2, .vertical = true, .increment = 1 } },
        .{ .scroll = .{ .number = 3, .vertical = true, .increment = 1 } },
        .{ .scroll = .{ .number = 4, .vertical = true, .increment = 1 } },
        .{ .scroll = .{ .number = 5, .vertical = true, .increment = 1 } },
        .{ .scroll = .{ .number = 6, .vertical = true, .increment = 1 } },
    } }});
    defer T.allocator.free(reply);
    var table: xi2.Table = .{};
    table.parse(reply, 0);
    const d = table.find(3).?;
    try T.expectEqual(@as(u8, xi2.max_scrolls), d.scroll_count);
    try T.expectEqual(xi2.Class.mouse, d.class);
}

// ---------------------------------------------------------------- mouse

test "a mouse: enter, move, down and up with button and buttons, then leave" {
    const b = try Bench.create();
    defer b.destroy();
    b.crossing(true, mouse_dev, 0, 10.5, 20.25);
    b.motion(mouse_dev, 11, 21, &.{ .{ .number = 0, .value = 11 }, .{ .number = 1, .value = 21 } });
    b.button(true, mouse_dev, 1, 0, 11, 21);
    b.button(false, mouse_dev, 1, 0, 11, 21);
    b.crossing(false, mouse_dev, 0, 11, 21);

    var e = try b.next();
    try T.expectEqual(input.PointerPhase.enter, e.phase);
    try T.expectEqual(input.legacy_mouse_id, e.id);
    try T.expectEqual(input.PointerKind.mouse, e.kind);
    try T.expectEqual(@as(f32, 10.5), e.x);
    try T.expectEqual(@as(f32, 20.25), e.y);
    try T.expect(!e.buttons.any() and !e.in_contact);
    e = try b.next();
    try T.expectEqual(input.PointerPhase.move, e.phase);
    try T.expectEqual(input.Button.none, e.button);
    try T.expectEqual(@as(f32, 11), e.x);
    e = try b.next();
    try T.expectEqual(input.PointerPhase.down, e.phase);
    try T.expectEqual(input.Button.primary, e.button);
    try T.expect(e.buttons.primary and e.in_contact);
    try T.expectEqual(@as(f32, 1), e.pressure);
    try T.expectEqual(@as(u32, 1001), e.time_ms);
    e = try b.next();
    try T.expectEqual(input.PointerPhase.up, e.phase);
    try T.expectEqual(input.Button.primary, e.button);
    try T.expect(!e.buttons.any() and !e.in_contact);
    try T.expectEqual(@as(f32, 0), e.pressure);
    e = try b.next();
    try T.expectEqual(input.PointerPhase.leave, e.phase);
    try b.expectEmpty();
}

test "the five buttons map to primary, middle, secondary, x1 and x2, and only the first down and last up are phases" {
    const b = try Bench.create();
    defer b.destroy();
    const pairs = [_]struct { n: u32, which: input.Button }{
        .{ .n = 1, .which = .primary }, .{ .n = 2, .which = .middle }, .{ .n = 3, .which = .secondary }, .{ .n = 8, .which = .x1 }, .{ .n = 9, .which = .x2 },
    };
    for (pairs) |p| b.button(true, mouse_dev, p.n, 0, 1, 1);
    var last: input.PointerEvent = undefined;
    for (pairs, 0..) |p, i| {
        last = try b.next();
        try T.expectEqual(if (i == 0) input.PointerPhase.down else .move, last.phase);
        try T.expectEqual(p.which, last.button);
        try T.expect(last.in_contact);
    }
    try T.expect(last.buttons.primary and last.buttons.middle and last.buttons.secondary and last.buttons.x1 and last.buttons.x2);
    for (pairs) |p| b.button(false, mouse_dev, p.n, 0, 1, 1);
    for (pairs, 0..) |p, i| {
        last = try b.next();
        try T.expectEqual(if (i == pairs.len - 1) input.PointerPhase.up else .move, last.phase);
        try T.expectEqual(p.which, last.button);
    }
    try T.expect(!last.buttons.any() and !last.in_contact);
    // A button the contract has no name for is ignored.
    b.button(true, mouse_dev, 12, 0, 1, 1);
    try b.expectEmpty();
}

test "buttons 4 to 7 of a device without scroll axes are one notch a press, with the Win32 sign" {
    const b = try Bench.create();
    defer b.destroy();
    const notches = [_]struct { n: u32, x: f32, y: f32 }{
        .{ .n = 4, .x = 0, .y = 1 }, .{ .n = 5, .x = 0, .y = -1 }, .{ .n = 6, .x = -1, .y = 0 }, .{ .n = 7, .x = 1, .y = 0 },
    };
    for (notches) |n| {
        b.button(true, mouse_dev, n.n, 0, 30, 40);
        b.button(false, mouse_dev, n.n, 0, 30, 40);
        const e = try b.next();
        try T.expectEqual(input.PointerPhase.wheel, e.phase);
        try T.expectEqual(input.legacy_mouse_id, e.id);
        try T.expectEqual(n.x, e.wheel_x);
        try T.expectEqual(n.y, e.wheel_y);
        try T.expectEqual(input.WheelUnit.notch, e.wheel_unit);
        try T.expectEqual(@as(f32, 30), e.x);
        try T.expectEqual(@as(f32, 40), e.y);
        try b.expectEmpty();
    }
}

test "buttons 4 to 7 a scrolling device emulates are dropped, a touch device's pointer events too" {
    const b = try Bench.create();
    defer b.destroy();
    for ([_]u32{ 4, 5, 6, 7 }) |n| {
        b.button(true, touchpad_dev, n, flags_emulated, 1, 1);
        b.button(false, touchpad_dev, n, flags_emulated, 1, 1);
    }
    b.button(true, screen_dev, 1, 0, 1, 1);
    b.motion(screen_dev, 2, 2, &.{});
    b.button(true, dependent_dev, 1, 0, 1, 1);
    b.crossing(true, screen_dev, 0, 1, 1);
    b.crossing(false, screen_dev, 0, 1, 1);
    try b.expectEmpty();
}

test "scroll valuators give fractional notches with the Win32 sign, without a move, and the emulated buttons add none" {
    const b = try Bench.create();
    defer b.destroy();
    // The vertical axis starts at 1000 (its class's value) and one notch is 15; the horizontal starts at -40.5.
    b.motion(touchpad_dev, 5, 6, &.{.{ .number = 2, .value = 1000 + 7.5 }});
    var e = try b.next();
    try T.expectEqual(input.PointerPhase.wheel, e.phase);
    try T.expectEqual(@as(f32, -0.5), e.wheel_y); // a positive valuator change scrolls down; away from the user is positive
    try T.expectEqual(@as(f32, 0), e.wheel_x);
    try T.expectEqual(@as(f32, 5), e.x);
    try T.expectEqual(@as(f32, 6), e.y);
    try b.expectEmpty();

    b.motion(touchpad_dev, 5, 6, &.{.{ .number = 2, .value = 1000 + 7.5 - 30 }});
    e = try b.next();
    try T.expectEqual(@as(f32, 2), e.wheel_y);

    b.motion(touchpad_dev, 5, 6, &.{.{ .number = 3, .value = -40.5 + 3 }});
    e = try b.next();
    try T.expectEqual(@as(f32, 0.2), e.wheel_x); // right is positive
    try T.expectEqual(@as(f32, 0), e.wheel_y);

    // Both axes at once make one wheel event of two deltas; an event with a position valuator is also a move.
    b.motion(touchpad_dev, 9, 9, &.{ .{ .number = 0, .value = 9 }, .{ .number = 2, .value = 1000 + 7.5 - 30 + 15 }, .{ .number = 3, .value = -40.5 + 3 - 15 } });
    e = try b.next();
    try T.expectEqual(input.PointerPhase.move, e.phase);
    e = try b.next();
    try T.expectEqual(input.PointerPhase.wheel, e.phase);
    try T.expectEqual(@as(f32, -1), e.wheel_y);
    try T.expectEqual(@as(f32, -1), e.wheel_x);
    try b.expectEmpty();

    // The wheel buttons the same device emulates for those events are dropped.
    b.button(true, touchpad_dev, 5, flags_emulated, 9, 9);
    b.button(false, touchpad_dev, 5, flags_emulated, 9, 9);
    try b.expectEmpty();
}

test "a scroll valuator seen the first time has no delta, and an axis with increment 0 never scrolls" {
    const b = try Bench.create();
    defer b.destroy();
    const reply = try queryReply(T.allocator, &.{.{ .id = 20, .classes = &.{
        .{ .scroll = .{ .number = 2, .vertical = true, .increment = 15 } },
        .{ .scroll = .{ .number = 3, .vertical = false, .increment = 0 } },
    } }});
    defer T.allocator.free(reply);
    b.p.table.parse(reply, pressure_atom);
    b.motion(20, 1, 1, &.{.{ .number = 2, .value = 500 }});
    try b.expectEmpty();
    b.motion(20, 1, 1, &.{.{ .number = 2, .value = 515 }});
    try T.expectEqual(@as(f32, -1), (try b.next()).wheel_y);
    b.motion(20, 1, 1, &.{.{ .number = 3, .value = 1 }});
    b.motion(20, 1, 1, &.{.{ .number = 3, .value = 9 }});
    try b.expectEmpty();
}

test "a pen reports its pressure from the valuator, as a pen id, and enters and leaves as one" {
    const b = try Bench.create();
    defer b.destroy();
    b.crossing(true, pen_dev, 0, 3, 4);
    b.motion(pen_dev, 3, 4, &.{ .{ .number = 0, .value = 3 }, .{ .number = 2, .value = 500 } });
    b.button(true, pen_dev, 1, 0, 3, 4);
    b.motion(pen_dev, 4, 4, &.{.{ .number = 2, .value = 1500 }});
    b.button(false, pen_dev, 1, 0, 4, 4);
    b.crossing(false, pen_dev, 0, 4, 4);
    const want_id = 0x4000_0000 | @as(u32, pen_dev);
    const phases = [_]input.PointerPhase{ .enter, .move, .down, .move, .up, .leave };
    const pressures = [_]f32{ 0, 0.25, 0.25, 0.75, 0.75, 0 };
    for (phases, pressures) |ph, pr| {
        const e = try b.next();
        try T.expectEqual(ph, e.phase);
        try T.expectEqual(input.PointerKind.pen, e.kind);
        try T.expectEqual(want_id, e.id);
        if (ph != .enter and ph != .leave and ph != .up) try T.expectEqual(pr, e.pressure);
    }
    try b.expectEmpty();
}

test "a drag released outside still gets its up, then the leave that came before it" {
    const b = try Bench.create();
    defer b.destroy();
    b.crossing(true, mouse_dev, 0, 5, 5);
    b.button(true, mouse_dev, 1, 0, 5, 5);
    b.crossing(false, mouse_dev, 0, 210, 5); // the pointer leaves while the button is down
    b.motion(mouse_dev, 300, -20, &.{}); // the grab keeps delivering, outside the window
    b.button(false, mouse_dev, 1, 0, 300, -20);
    const want = [_]input.PointerPhase{ .enter, .down, .move, .up, .leave };
    var xs: [5]f32 = undefined;
    for (want, 0..) |ph, i| {
        const e = try b.next();
        try T.expectEqual(ph, e.phase);
        xs[i] = e.x;
    }
    try T.expectEqual(@as(f32, 300), xs[3]);
    try T.expectEqual(@as(f32, 210), xs[4]); // the leave keeps where the pointer left
    try b.expectEmpty();
}

test "a leave the server sends after the ungrab comes right after the up, and one undone by a re-entry is never sent" {
    const b = try Bench.create();
    defer b.destroy();
    b.button(true, mouse_dev, 1, 0, 5, 5);
    b.button(false, mouse_dev, 1, 0, 9, 9);
    b.crossing(false, mouse_dev, 0, 9, 9);
    try T.expectEqual(input.PointerPhase.down, (try b.next()).phase);
    try T.expectEqual(input.PointerPhase.up, (try b.next()).phase);
    try T.expectEqual(input.PointerPhase.leave, (try b.next()).phase);
    try b.expectEmpty();

    b.crossing(true, mouse_dev, 0, 5, 5);
    b.button(true, mouse_dev, 1, 0, 5, 5);
    b.crossing(false, mouse_dev, 0, 210, 5);
    b.crossing(true, mouse_dev, 0, 190, 5);
    b.button(false, mouse_dev, 1, 0, 190, 5);
    try T.expectEqual(input.PointerPhase.enter, (try b.next()).phase);
    try T.expectEqual(input.PointerPhase.down, (try b.next()).phase);
    try T.expectEqual(input.PointerPhase.up, (try b.next()).phase);
    try b.expectEmpty();

    // A held leave that the up delivered is not sent twice when the server's own follows (the ungrab's).
    b.crossing(true, mouse_dev, 0, 5, 5);
    b.button(true, mouse_dev, 1, 0, 5, 5);
    b.crossing(false, mouse_dev, 0, 210, 5);
    b.button(false, mouse_dev, 1, 0, 300, 5);
    b.crossing(false, mouse_dev, 0, 300, 5);
    try T.expectEqual(input.PointerPhase.down, (try b.next()).phase);
    try T.expectEqual(input.PointerPhase.up, (try b.next()).phase);
    try T.expectEqual(input.PointerPhase.leave, (try b.next()).phase);
    try b.expectEmpty();
    // And an enter for a pointer already known to be inside is not sent again.
    b.crossing(true, mouse_dev, 0, 1, 1);
    b.crossing(true, mouse_dev, 0, 2, 2);
    try T.expectEqual(input.PointerPhase.enter, (try b.next()).phase);
    try b.expectEmpty();
}

test "crossings through the window, other windows' events and short packets are ignored" {
    const b = try Bench.create();
    defer b.destroy();
    b.crossing(true, mouse_dev, 1, 1, 1); // NotifyVirtual
    b.crossing(false, mouse_dev, 4, 1, 1); // NotifyNonlinearVirtual
    var buf: [512]u8 = undefined;
    var n = deviceEvent(&buf, xi2.evtype.motion, mouse_dev, 0, 0, 1, 1, &.{}).len;
    put32(&buf, 24, window + 1);
    _ = b.feed(buf[0..n]);
    n = deviceEvent(&buf, xi2.evtype.touch_begin, screen_dev, 1, 0, 1, 1, &.{}).len;
    put32(&buf, 24, window + 1);
    _ = b.feed(buf[0..n]);
    n = deviceEvent(&buf, xi2.evtype.motion, mouse_dev, 0, 0, 1, 1, &.{}).len;
    _ = b.feed(buf[0..60]);
    _ = b.feed(buf[0..9]);
    _ = b.feed(&.{});
    try b.expectEmpty();
    // A valuator mask that claims more than the packet holds yields a plain move, never a read past the end.
    put16(&buf, 50, 200);
    _ = b.feed(buf[0..n]);
    try T.expectEqual(input.PointerPhase.move, (try b.next()).phase);
}

test "device and hierarchy changes ask for the devices to be read again" {
    const b = try Bench.create();
    defer b.destroy();
    var buf: [512]u8 = undefined;
    try T.expectEqual(xi2.Pointer.Outcome.devices_changed, b.feed(deviceEvent(&buf, xi2.evtype.device_changed, 2, 0, 0, 0, 0, &.{})));
    try T.expectEqual(xi2.Pointer.Outcome.devices_changed, b.feed(deviceEvent(&buf, xi2.evtype.hierarchy_changed, 2, 0, 0, 0, 0, &.{})));
    try T.expectEqual(xi2.Pointer.Outcome.handled, b.feed(deviceEvent(&buf, xi2.evtype.motion, 2, 0, 0, 0, 0, &.{})));
}

// ---------------------------------------------------------------- touch

fn touch(b: *Bench, ty: u16, source: u16, id: u32, x: f32, y: f32) void {
    _ = b.feed(deviceEvent(&b.buf, ty, source, id, 0, x, y, &.{}));
}

test "two contacts get distinct stable ids with enter, down, move, up and leave each" {
    const b = try Bench.create();
    defer b.destroy();
    touch(b, xi2.evtype.touch_begin, screen_dev, 7, 10, 10);
    touch(b, xi2.evtype.touch_begin, screen_dev, 8, 50, 60);
    touch(b, xi2.evtype.touch_update, screen_dev, 7, 11, 10);
    touch(b, xi2.evtype.touch_update, screen_dev, 8, 51, 60);
    touch(b, xi2.evtype.touch_end, screen_dev, 7, 11, 10);
    touch(b, xi2.evtype.touch_end, screen_dev, 8, 51, 60);

    const Want = struct { id: u32, phase: input.PointerPhase };
    const want = [_]Want{
        .{ .id = 7, .phase = .enter }, .{ .id = 7, .phase = .down },  .{ .id = 8, .phase = .enter }, .{ .id = 8, .phase = .down },
        .{ .id = 7, .phase = .move },  .{ .id = 8, .phase = .move },  .{ .id = 7, .phase = .up },    .{ .id = 7, .phase = .leave },
        .{ .id = 8, .phase = .up },    .{ .id = 8, .phase = .leave },
    };
    for (want) |w| {
        const e = try b.next();
        try T.expectEqual(w.id, e.id);
        try T.expectEqual(w.phase, e.phase);
        try T.expectEqual(input.PointerKind.touch, e.kind);
        switch (w.phase) {
            .down, .move => try T.expect(e.in_contact and e.buttons.primary and e.pressure == 1),
            .up => try T.expect(!e.in_contact and !e.buttons.any() and e.button == .primary),
            else => try T.expect(!e.in_contact and !e.buttons.any()),
        }
        if (w.phase == .down) try T.expectEqual(input.Button.primary, e.button);
    }
    try b.expectEmpty();
}

test "a touch from a dependent device (a touchpad's contacts) is not pointer input" {
    const b = try Bench.create();
    defer b.destroy();
    touch(b, xi2.evtype.touch_begin, dependent_dev, 1, 1, 1);
    touch(b, xi2.evtype.touch_end, dependent_dev, 1, 1, 1);
    try b.expectEmpty();
}

const TouchTally = struct {
    downs: [input.max_contacts]u32 = @splat(0),
    ups: [input.max_contacts]u32 = @splat(0),
    enters: [input.max_contacts]u32 = @splat(0),
    leaves: [input.max_contacts]u32 = @splat(0),
    ids: [input.max_contacts]u32 = undefined,
    n: usize = 0,
    start_x: [input.max_contacts]f32 = @splat(0),
    last_x: [input.max_contacts]f32 = @splat(-1),

    fn slot(self: *TouchTally, id: u32) !usize {
        for (self.ids[0..self.n], 0..) |v, i| if (v == id) return i;
        if (self.n == self.ids.len) return error.TooManyDistinctIds;
        self.ids[self.n] = id;
        self.n += 1;
        return self.n - 1;
    }

    /// Consumes the queue; fails when a contact's events come out of order.
    fn drain(self: *TouchTally, q: *input.InputQueue) !void {
        while (q.pop()) |ev| {
            const p = ev.pointer;
            const s = try self.slot(p.id);
            switch (p.phase) {
                .enter => {
                    self.enters[s] += 1;
                    try T.expectEqual(@as(u32, 1), self.enters[s]);
                },
                .down => {
                    self.downs[s] += 1;
                    self.start_x[s] = p.x;
                    try T.expect(self.enters[s] == 1 and self.downs[s] == 1);
                },
                .move => {
                    try T.expect(self.downs[s] == 1 and self.ups[s] == 0);
                    self.last_x[s] = p.x;
                },
                .up => {
                    self.ups[s] += 1;
                    try T.expect(self.downs[s] == 1);
                },
                .leave => {
                    self.leaves[s] += 1;
                    try T.expect(self.ups[s] == 1);
                },
                else => return error.UnexpectedPhase,
            }
        }
    }

    fn expectAll(self: *const TouchTally, n: usize) !void {
        try T.expectEqual(n, self.n);
        for (0..n) |i| try T.expectEqual([_]u32{ 1, 1, 1, 1 }, [_]u32{ self.enters[i], self.downs[i], self.ups[i], self.leaves[i] });
    }
};

const sweep = 37;

/// `n` contacts down, `reports` updates of all of them with nobody draining, all up; then everything is drained.
fn contactsUndrained(n: u32, reports: u32) !void {
    const b = try Bench.create();
    defer b.destroy();
    var tally: TouchTally = .{};
    for (0..n) |i| touch(b, xi2.evtype.touch_begin, screen_dev, @intCast(i + 1), @floatFromInt(i % 10 * 20), @floatFromInt(i / 10 * 10));
    for (1..reports + 1) |k| {
        for (0..n) |i| touch(b, xi2.evtype.touch_update, screen_dev, @intCast(i + 1), @floatFromInt(i % 10 * 20 + k % sweep), @floatFromInt(i / 10 * 10));
    }
    for (0..n) |i| touch(b, xi2.evtype.touch_end, screen_dev, @intCast(i + 1), @floatFromInt(i % 10 * 20 + reports % sweep), @floatFromInt(i / 10 * 10));
    try tally.drain(&b.q);
    try tally.expectAll(n);
    try T.expectEqual(@as(u64, 0), b.q.lostTransitions());
    for (0..n) |i| try T.expectEqual(@as(f32, @floatFromInt(reports % sweep)), tally.last_x[i] - tally.start_x[i]);
}

test "multi-touch: 2 contacts never drained across many reports still lose no transition" {
    try contactsUndrained(2, 20);
}

test "multi-touch: 80 contacts never drained across more reports than the queue holds still lose no transition" {
    try contactsUndrained(80, 20);
}

test "multi-touch: 80 contacts drained after every report" {
    const b = try Bench.create();
    defer b.destroy();
    const n = 80;
    var tally: TouchTally = .{};
    for (0..n) |i| touch(b, xi2.evtype.touch_begin, screen_dev, @intCast(i + 1), @floatFromInt(i), 0);
    try tally.drain(&b.q);
    for (1..4) |k| {
        for (0..n) |i| touch(b, xi2.evtype.touch_update, screen_dev, @intCast(i + 1), @floatFromInt(i + k), 0);
        try tally.drain(&b.q);
    }
    for (0..n) |i| touch(b, xi2.evtype.touch_end, screen_dev, @intCast(i + 1), @floatFromInt(i + 4), 0);
    try tally.drain(&b.q);
    try tally.expectAll(n);
    try T.expectEqual(@as(u64, 0), b.q.dropped());
}

// ---------------------------------------------------------------- against a server

/// A server, the `DISPLAY` pointing at it, and a second connection that injects input with XTEST.
const Rig = struct {
    srv: xvfb.Server,
    poke: x11.Conn,
    xtest: u8,
    saved_xauth: ?[:0]u8,

    fn start(opts: xvfb.Options) !*Rig {
        const self = try T.allocator.create(Rig);
        errdefer T.allocator.destroy(self);
        self.srv = try xvfb.Server.start(opts);
        errdefer self.srv.stop();
        self.saved_xauth = if (std.c.getenv("XAUTHORITY")) |p| try T.allocator.dupeSentinel(u8, std.mem.span(p), 0) else null;
        xvfb.setEnv("XAUTHORITY", no_auth);
        xvfb.useDisplay(&self.srv);
        self.poke = try x11.Conn.connect(T.allocator, .{ .display = self.srv.display(), .authority_file = no_auth });
        errdefer self.poke.deinit();
        self.xtest = if (try self.poke.queryExtension("XTEST")) |e| e.major_opcode else 0;
        return self;
    }

    fn stop(self: *Rig) void {
        self.poke.deinit();
        xvfb.clearDisplay();
        xvfb.restoreEnv("XAUTHORITY", self.saved_xauth);
        if (self.saved_xauth) |p| T.allocator.free(p);
        self.srv.stop();
        T.allocator.destroy(self);
    }

    /// `XTestFakeInput`: a core event type (4 button press, 5 release, 6 motion), its detail, and the position for motion.
    fn fake(self: *Rig, ty: u8, detail: u8, x: i16, y: i16) !void {
        _ = try self.poke.request(fakeInput, .{ self.xtest, ty, detail, self.poke.setup.root, x, y });
        try self.poke.sync();
    }

    fn move(self: *Rig, x: i16, y: i16) !void {
        try self.fake(6, 0, x, y);
    }

    fn button(self: *Rig, n: u8, press: bool) !void {
        try self.fake(if (press) 4 else 5, n, 0, 0);
    }
};

fn fakeInput(w: *std.Io.Writer, xtest: u8, ty: u8, detail: u8, root: u32, x: i16, y: i16) x11.EncodeError!void {
    try w.writeAll(&.{ xtest, 2, 9, 0, ty, detail, 0, 0 });
    try w.writeInt(u32, 0, .little); // now
    try w.writeInt(u32, root, .little);
    try w.splatByteAll(0, 8);
    try w.writeInt(i16, x, .little);
    try w.writeInt(i16, y, .little);
    try w.splatByteAll(0, 8);
}

/// A visible host with its child, the server's events pumped in.
const Windows = struct {
    host: *win.HostWindow,
    child: *win.ChildWindow,

    fn create() !Windows {
        const host = try win.HostWindow.create(T.allocator, "pointer", 200, 150, true, .x11);
        errdefer host.destroy();
        const child = try win.ChildWindow.create(T.allocator, .{ .host = host }, .{});
        errdefer child.destroy();
        host.attach(child);
        return .{ .host = host, .child = child };
    }

    fn destroy(self: Windows) void {
        self.child.destroy();
        self.host.destroy();
    }

    /// Everything the server has made of the injected input is in the child's queue when this returns.
    fn settle(self: Windows) !void {
        try self.host.conn.sync();
        _ = self.host.pump();
    }

    fn next(self: Windows) !input.PointerEvent {
        while (self.child.input.pop()) |ev| switch (ev) {
            .pointer => |p| return p,
            else => {},
        };
        return error.QueueEmpty;
    }

    fn expectPhase(self: Windows, phase: input.PointerPhase) !input.PointerEvent {
        const e = try self.next();
        try T.expectEqual(phase, e.phase);
        return e;
    }
};

test "XTEST motion, the five buttons and the wheel buttons arrive as pointer events" {
    const rig = try Rig.start(.{});
    defer rig.stop();
    const w = try Windows.create();
    defer w.destroy();

    try rig.move(50, 40);
    try w.settle();
    var e = try w.expectPhase(.enter);
    try T.expectEqual(input.legacy_mouse_id, e.id);
    try T.expectEqual(@as(f32, 50), e.x);
    try T.expectEqual(@as(f32, 40), e.y);
    e = try w.expectPhase(.move);
    try T.expectEqual(@as(f32, 50), e.x);
    try T.expectEqual(@as(f32, 40), e.y);
    try T.expect(!e.buttons.any());

    const buttons = [_]struct { n: u8, which: input.Button }{
        .{ .n = 1, .which = .primary }, .{ .n = 2, .which = .middle }, .{ .n = 3, .which = .secondary }, .{ .n = 8, .which = .x1 }, .{ .n = 9, .which = .x2 },
    };
    for (buttons) |bt| {
        try rig.button(bt.n, true);
        try rig.button(bt.n, false);
        try w.settle();
        e = try w.expectPhase(.down);
        try T.expectEqual(bt.which, e.button);
        try T.expect(e.in_contact and e.buttons.any());
        e = try w.expectPhase(.up);
        try T.expectEqual(bt.which, e.button);
        try T.expect(!e.buttons.any());
        try T.expectEqual(@as(f32, 50), e.x);
    }

    const wheels = [_]struct { n: u8, x: f32, y: f32 }{
        .{ .n = 4, .x = 0, .y = 1 }, .{ .n = 5, .x = 0, .y = -1 }, .{ .n = 6, .x = -1, .y = 0 }, .{ .n = 7, .x = 1, .y = 0 },
    };
    for (wheels) |wh| {
        try rig.button(wh.n, true);
        try rig.button(wh.n, false);
        try w.settle();
        e = try w.expectPhase(.wheel);
        try T.expectEqual(wh.x, e.wheel_x);
        try T.expectEqual(wh.y, e.wheel_y);
        try T.expectEqual(@as(f32, 50), e.x);
    }
    try T.expectError(error.QueueEmpty, w.next());

    // Out of the window: a leave.
    try rig.move(500, 400);
    try w.settle();
    _ = try w.expectPhase(.leave);
    try T.expectError(error.QueueEmpty, w.next());
}

test "a drag released outside the window still gets its up, then the leave" {
    const rig = try Rig.start(.{});
    defer rig.stop();
    const w = try Windows.create();
    defer w.destroy();
    try rig.move(20, 30);
    try rig.button(1, true);
    try rig.move(400, 300);
    try rig.move(410, 310);
    try rig.button(1, false);
    try w.settle();
    _ = try w.expectPhase(.enter);
    _ = try w.expectPhase(.move);
    var e = try w.expectPhase(.down);
    try T.expectEqual(@as(f32, 20), e.x);
    // The grab keeps the drag coming, in coordinates outside the window.
    e = try w.expectPhase(.move);
    try T.expectEqual(@as(f32, 400), e.x);
    try T.expect(e.buttons.primary);
    e = try w.expectPhase(.move);
    try T.expectEqual(@as(f32, 410), e.x);
    e = try w.expectPhase(.up);
    try T.expectEqual(@as(f32, 410), e.x);
    _ = try w.expectPhase(.leave);
    try T.expectError(error.QueueEmpty, w.next());
}

/// `XIChangeHierarchy` (minor 43) with one `AddMaster`: a new master pointer and keyboard pair named `name`.
fn addMaster(w: *std.Io.Writer, xi_opcode: u8, name: []const u8) x11.EncodeError!void {
    const padded = (name.len + 3) & ~@as(usize, 3);
    try w.writeAll(&.{ xi_opcode, 43 });
    try w.writeInt(u16, @intCast((8 + 8 + padded) / 4), .little);
    try w.writeAll(&.{ 1, 0, 0, 0 }); // one change
    try w.writeInt(u16, 1, .little); // XIAddMaster
    try w.writeInt(u16, @intCast((8 + padded) / 4), .little);
    try w.writeInt(u16, @intCast(name.len), .little);
    try w.writeAll(&.{ 1, 1 }); // send core events, enabled
    try w.writeAll(name);
    try w.splatByteAll(0, padded - name.len);
}

test "a device added while the window lives is found: the hierarchy event makes the window read the devices again" {
    const rig = try Rig.start(.{});
    defer rig.stop();
    const w = try Windows.create();
    defer w.destroy();
    const before = w.child.xi.table.len;
    try T.expect(before > 0);
    _ = try rig.poke.request(addMaster, .{ w.child.xi.opcode, "wgz test" });
    try rig.poke.sync();
    try w.settle();
    try T.expect(w.child.xi.table.len > before);
}

/// Answers the first two requests of a connection (`QueryExtension`, then `XIQueryVersion`) as a server with `present`
/// XInput of `major`.`minor` would, after the setup.
fn serveXi(f: *x11_tests.Fake, setup: []const u8, present: bool, major: u16, minor: u16) void {
    const rc = std.os.linux.accept(f.fd, null, null);
    if (std.os.linux.errno(rc) != .SUCCESS) return;
    const conn: i32 = @intCast(rc);
    defer _ = std.os.linux.close(conn);
    var buf: [256]u8 = undefined;
    _ = std.os.linux.read(conn, &buf, buf.len);
    _ = std.os.linux.write(conn, setup.ptr, setup.len);
    var reply: [32]u8 = @splat(0);
    reply[0] = 1;
    put16(&reply, 2, 1);
    reply[8] = @intFromBool(present);
    reply[9] = opcode;
    _ = std.os.linux.read(conn, &buf, buf.len);
    _ = std.os.linux.write(conn, &reply, reply.len);
    if (!present) return;
    @memset(&reply, 0);
    reply[0] = 1;
    put16(&reply, 2, 2);
    put16(&reply, 8, major);
    put16(&reply, 10, minor);
    _ = std.os.linux.read(conn, &buf, buf.len);
    _ = std.os.linux.write(conn, &reply, reply.len);
}

fn initAgainst(present: bool, major: u16, minor: u16) !void {
    var f = try x11_tests.Fake.start();
    defer f.stop();
    const setup = try x11_tests.setupReply(T.allocator, &.{.{ .root = 0x100, .root_visual = 0x20, .depth = 24, .width = 100, .height = 50, .depths = &.{} }});
    defer T.allocator.free(setup);
    const t = try std.Thread.spawn(.{}, serveXi, .{ &f, setup, present, major, minor });
    defer t.join();
    var c = try x11.Conn.connect(T.allocator, x11_tests.fakeOptions(&f));
    defer c.deinit();
    _ = try xi2.Pointer.init(&c, 0x400001);
}

test "a server without the XInput extension, or with one older than 2.2, is MissingExtension" {
    try T.expectError(error.MissingExtension, initAgainst(false, 0, 0));
    try T.expectError(error.MissingExtension, initAgainst(true, 2, 1));
    try T.expectError(error.MissingExtension, initAgainst(true, 2, 0));
    try T.expectError(error.MissingExtension, initAgainst(true, 1, 5));
    // 2.2 gets past the check: the fake then hangs up, which is not a missing extension.
    try T.expectError(error.ConnectionClosed, initAgainst(true, 2, 2));
}
