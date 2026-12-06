//! Tests of `x11.zig`: encoders, decoders and parsers over bytes (no server), then the connection against a real Xvfb of the
//! test's own (`xt.zig`) and against fake servers that misbehave.
const std = @import("std");
const linux = std.os.linux;
const x11 = @import("x11.zig");
const xt = @import("testing.zig");
const T = std.testing;

// ---------------------------------------------------------------- display names

test "parseDisplay reads host, number and screen" {
    const a = try x11.parseDisplay(":0");
    try T.expectEqualStrings("", a.host);
    try T.expectEqual(@as(u16, 0), a.number);
    try T.expectEqual(@as(u16, 0), a.screen);
    try T.expect(!a.tcp);

    const b = try x11.parseDisplay("unix:12.3");
    try T.expectEqualStrings("unix", b.host);
    try T.expectEqual(@as(u16, 12), b.number);
    try T.expectEqual(@as(u16, 3), b.screen);

    const c = try x11.parseDisplay("tcp/example.org:1");
    try T.expectEqualStrings("example.org", c.host);
    try T.expect(c.tcp);

    const d = try x11.parseDisplay("[::1]:2");
    try T.expectEqualStrings("::1", d.host);
    try T.expectEqual(@as(u16, 2), d.number);

    const e = try x11.parseDisplay("fe80::1:4");
    try T.expectEqualStrings("fe80::1", e.host);
    try T.expectEqual(@as(u16, 4), e.number);

    const f = try x11.parseDisplay("inet/:5");
    try T.expectEqualStrings("", f.host);
    try T.expect(f.tcp);
}

test "parseDisplay refuses what is not a display name" {
    for ([_][]const u8{ "", "host", ":", ":x", ":1.", ":1.y", "host::0", ":70000", ":-1" }) |bad| {
        try T.expectError(error.BadDisplay, x11.parseDisplay(bad));
    }
}

test "unixPath names the socket of a display" {
    var buf: [32]u8 = undefined;
    try T.expectEqualStrings("/tmp/.X11-unix/X42", x11.unixPath(&buf, 42));
}

// ---------------------------------------------------------------- authority file

fn authFile(a: std.mem.Allocator, entries: []const x11.AuthEntry) ![]u8 {
    var w: std.Io.Writer.Allocating = .init(a);
    errdefer w.deinit();
    for (entries) |e| try x11.writeAuthEntry(&w.writer, e);
    return w.toOwnedSlice();
}

const cookie_a = "0123456789abcdef";
const cookie_b = "fedcba9876543210";
const mit = "MIT-MAGIC-COOKIE-1";

test "findCookie matches by family, host and display number" {
    const file = try authFile(T.allocator, &.{
        .{ .family = x11.family.local, .address = "otherhost", .number = "0", .name = mit, .data = "wrong-host-cookie" },
        .{ .family = x11.family.local, .address = "box", .number = "1", .name = mit, .data = "wrong-number-cookie" },
        .{ .family = x11.family.local, .address = "box", .number = "0", .name = "XDM-AUTHORIZATION-1", .data = "wrong-name-cookie" },
        .{ .family = x11.family.local, .address = "box", .number = "0", .name = mit, .data = cookie_a },
        .{ .family = x11.family.internet, .address = &.{ 10, 0, 0, 7 }, .number = "0", .name = mit, .data = cookie_b },
    });
    defer T.allocator.free(file);
    // Local connection: the Local entry for this host name and number.
    try T.expectEqualStrings(cookie_a, x11.findCookie(file, .{ .number = 0, .local = true, .hostname = "box" }).?);
    // No entry for display 2, or for another host.
    try T.expect(x11.findCookie(file, .{ .number = 2, .local = true, .hostname = "box" }) == null);
    try T.expect(x11.findCookie(file, .{ .number = 0, .local = true, .hostname = "elsewhere" }) == null);
    // A remote connection matches by the peer's address, and an Internet entry never matches a local connection.
    try T.expectEqualStrings(cookie_b, x11.findCookie(file, .{ .number = 0, .local = false, .hostname = "box", .peer = &.{ 10, 0, 0, 7 } }).?);
    try T.expect(x11.findCookie(file, .{ .number = 0, .local = false, .hostname = "box", .peer = &.{ 10, 0, 0, 8 } }) == null);
}

test "findCookie honours wild, localhost, empty number and IPv6 entries" {
    const wild = try authFile(T.allocator, &.{.{ .family = x11.family.wild, .address = "", .number = "", .name = mit, .data = cookie_a }});
    defer T.allocator.free(wild);
    try T.expectEqualStrings(cookie_a, x11.findCookie(wild, .{ .number = 9, .local = false, .hostname = "x" }).?);

    const lh = try authFile(T.allocator, &.{.{ .family = x11.family.localhost, .address = "", .number = "3", .name = mit, .data = cookie_b }});
    defer T.allocator.free(lh);
    try T.expectEqualStrings(cookie_b, x11.findCookie(lh, .{ .number = 3, .local = true, .hostname = "any" }).?);
    try T.expect(x11.findCookie(lh, .{ .number = 3, .local = false, .hostname = "any" }) == null);

    const v6 = [_]u8{ 0xfe, 0x80 } ++ @as([13]u8, @splat(0)) ++ [_]u8{1};
    const six = try authFile(T.allocator, &.{.{ .family = x11.family.internet6, .address = &v6, .number = "0", .name = mit, .data = cookie_a }});
    defer T.allocator.free(six);
    try T.expectEqualStrings(cookie_a, x11.findCookie(six, .{ .number = 0, .local = false, .hostname = "x", .peer = &v6 }).?);

    const unknown = try authFile(T.allocator, &.{.{ .family = 7777, .address = "", .number = "", .name = mit, .data = cookie_a }});
    defer T.allocator.free(unknown);
    try T.expect(x11.findCookie(unknown, .{ .number = 0, .local = true, .hostname = "x" }) == null);
}

test "AuthIterator stops at a truncated record and findCookie finds nothing in an empty file" {
    const file = try authFile(T.allocator, &.{
        .{ .family = x11.family.wild, .address = "", .number = "", .name = mit, .data = cookie_a },
        .{ .family = x11.family.wild, .address = "", .number = "", .name = mit, .data = cookie_b },
    });
    defer T.allocator.free(file);
    var it: x11.AuthIterator = .{ .bytes = file };
    try T.expect(it.next() != null);
    try T.expect(it.next() != null);
    try T.expect(it.next() == null);
    // Every proper prefix yields at most the whole records in it, never a crash.
    for (0..file.len) |n| {
        var cut: x11.AuthIterator = .{ .bytes = file[0..n] };
        var count: usize = 0;
        while (cut.next() != null) count += 1;
        try T.expect(count <= 1);
    }
    try T.expect(x11.findCookie("", .{ .number = 0, .local = true, .hostname = "x" }) == null);
}

// ---------------------------------------------------------------- encoders

fn encoded(comptime enc: anytype, args: anytype) ![]u8 {
    var w: std.Io.Writer.Allocating = .init(T.allocator);
    errdefer w.deinit();
    try @call(.auto, enc, .{&w.writer} ++ args);
    return w.toOwnedSlice();
}

test "CreateWindow encodes the fixed fields and the attribute values in bit order" {
    const bytes = try encoded(x11.req.createWindow, .{x11.CreateWindowArgs{
        .id = 0x400001,
        .parent = 0x2a,
        .x = -3,
        .y = 4,
        .width = 800,
        .height = 600,
        .attrs = .{ .background_pixmap = 0, .background_pixel = 7, .override_redirect = true, .event_mask = 0x20000 },
    }});
    defer T.allocator.free(bytes);
    try T.expectEqualSlices(u8, &.{
        1, 0, 12, 0, // opcode, depth, length 8 + 4 values
        0x01, 0x00, 0x40, 0, // window
        0x2a, 0, 0, 0, // parent
        0xfd, 0xff, 4, 0, // x, y
        0x20, 3, 0x58, 2, // width 800, height 600
        0, 0, 1, 0, // border, InputOutput
        0, 0, 0, 0, // visual CopyFromParent
        0x03, 0x0a, 0, 0, // mask: pixmap | pixel | override | event mask
        0, 0, 0, 0, // pixmap None
        7, 0, 0, 0, // pixel
        1, 0, 0, 0, // override
        0, 0, 2, 0, // event mask
    }, bytes);
}

test "ChangeWindowAttributes encodes the mask and values" {
    const bytes = try encoded(x11.req.changeWindowAttributes, .{ @as(u32, 5), x11.WindowAttrs{ .event_mask = x11.mask.property_change } });
    defer T.allocator.free(bytes);
    try T.expectEqualSlices(u8, &.{ 2, 0, 4, 0, 5, 0, 0, 0, 0, 8, 0, 0, 0, 0, 0x40, 0 }, bytes);
}

test "single-window requests are two words" {
    inline for (.{ .{ x11.req.destroyWindow, 4 }, .{ x11.req.mapWindow, 8 }, .{ x11.req.unmapWindow, 10 }, .{ x11.req.getGeometry, 14 } }) |c| {
        const bytes = try encoded(c[0], .{@as(u32, 0x01020304)});
        defer T.allocator.free(bytes);
        try T.expectEqualSlices(u8, &.{ c[1], 0, 2, 0, 4, 3, 2, 1 }, bytes);
    }
}

test "TranslateCoordinates takes a window's origin to the root" {
    const bytes = try encoded(x11.req.translateCoordinates, .{ @as(u32, 0x01020304), @as(u32, 0x0a0b0c0d), @as(i16, -2), @as(i16, 3) });
    defer T.allocator.free(bytes);
    try T.expectEqualSlices(u8, &.{ 40, 0, 4, 0, 4, 3, 2, 1, 0x0d, 0x0c, 0x0b, 0x0a, 0xfe, 0xff, 3, 0 }, bytes);
}

test "GetImage asks for every plane of a rectangle in ZPixmap format" {
    const bytes = try encoded(x11.req.getImage, .{ @as(u32, 0x01020304), @as(i16, -2), @as(i16, 3), @as(u16, 40), @as(u16, 30) });
    defer T.allocator.free(bytes);
    try T.expectEqualSlices(u8, &.{ 73, 2, 5, 0, 4, 3, 2, 1, 0xfe, 0xff, 3, 0, 40, 0, 30, 0, 0xff, 0xff, 0xff, 0xff }, bytes);
}

test "ConfigureWindow lists the chosen fields in bit order" {
    const bytes = try encoded(x11.req.configureWindow, .{ @as(u32, 9), x11.Configure{ .x = -1, .width = 10, .height = 20 } });
    defer T.allocator.free(bytes);
    try T.expectEqualSlices(u8, &.{
        12, 0, 6, 0,
        9,  0, 0, 0,
        13,   0,    0,    0, // mask x | width | height
        0xff, 0xff, 0xff, 0xff,
        10,   0,    0,    0,
        20,   0,    0,    0,
    }, bytes);
    const y = try encoded(x11.req.configureWindow, .{ @as(u32, 9), x11.Configure{ .y = 5 } });
    defer T.allocator.free(y);
    try T.expectEqualSlices(u8, &.{ 12, 0, 4, 0, 9, 0, 0, 0, 2, 0, 0, 0, 5, 0, 0, 0 }, y);
}

test "InternAtom pads the name to a word" {
    const bytes = try encoded(x11.req.internAtom, .{ @as(?[]const u8, null) orelse "WM_NAME", true });
    defer T.allocator.free(bytes);
    try T.expectEqualSlices(u8, &.{ 16, 1, 4, 0, 7, 0, 0, 0, 'W', 'M', '_', 'N', 'A', 'M', 'E', 0 }, bytes);
    const exact = try encoded(x11.req.internAtom, .{ @as([]const u8, "ABCD"), false });
    defer T.allocator.free(exact);
    try T.expectEqual(@as(usize, 12), exact.len);
    try T.expectEqual(@as(u8, 3), exact[2]);
}

test "ChangeProperty counts units of the format and pads the data" {
    const bytes = try encoded(x11.req.changeProperty, .{ @as(u32, 1), @as(u32, 2), @as(u32, 3), @as(u8, 8), x11.PropertyMode.append, @as([]const u8, "abcde") });
    defer T.allocator.free(bytes);
    try T.expectEqualSlices(u8, &.{
        18,  2,   8,   0,
        1,   0,   0,   0,
        2,   0,   0,   0,
        3,   0,   0,   0,
        8,   0,   0,   0,
        5,   0,   0,   0,
        'a', 'b', 'c', 'd',
        'e', 0,   0,   0,
    }, bytes);
    const words = [_]u32{ 0xAABBCCDD, 1 };
    const w32 = try encoded(x11.req.changeProperty, .{ @as(u32, 1), @as(u32, 2), @as(u32, 3), @as(u8, 32), x11.PropertyMode.replace, @as([]const u8, std.mem.sliceAsBytes(&words)) });
    defer T.allocator.free(w32);
    try T.expectEqual(@as(u8, 8), w32[2]);
    try T.expectEqual(@as(u8, 32), w32[16]); // format
    try T.expectEqual(@as(u8, 2), w32[20]); // two units
}

test "GetProperty, SendEvent and GetInputFocus" {
    const g = try encoded(x11.req.getProperty, .{ @as(u32, 1), @as(u32, 2), @as(u32, 3), @as(u32, 4) });
    defer T.allocator.free(g);
    try T.expectEqualSlices(u8, &.{ 20, 0, 6, 0, 1, 0, 0, 0, 2, 0, 0, 0, 0, 0, 0, 0, 3, 0, 0, 0, 4, 0, 0, 0 }, g);

    const ev = x11.clientMessageEvent(7, 8, .{ 1, 2, 3, 4, 5 });
    const s = try encoded(x11.req.sendEvent, .{ @as(u32, 6), true, @as(u32, 0x180000), &ev });
    defer T.allocator.free(s);
    try T.expectEqual(@as(usize, 44), s.len);
    try T.expectEqualSlices(u8, &.{ 25, 1, 11, 0, 6, 0, 0, 0, 0, 0, 0x18, 0 }, s[0..12]);
    try T.expectEqualSlices(u8, &ev, s[12..]);

    const f = try encoded(x11.req.getInputFocus, .{});
    defer T.allocator.free(f);
    try T.expectEqualSlices(u8, &.{ 43, 0, 1, 0 }, f);

    const sf = try encoded(x11.req.setInputFocus, .{ @as(u32, 0x0400007), @as(u8, 2) });
    defer T.allocator.free(sf);
    try T.expectEqualSlices(u8, &.{ 42, 2, 3, 0, 7, 0, 0x40, 0, 0, 0, 0, 0 }, sf);
}

test "a request longer than the protocol allows is RequestTooLong, a full writer is WriteFailed" {
    const big = try T.allocator.alloc(u8, 4 * 65536);
    defer T.allocator.free(big);
    var sink: std.Io.Writer.Discarding = .init(&.{});
    try T.expectError(error.RequestTooLong, x11.req.changeProperty(&sink.writer, 1, 2, 3, 8, .replace, big));
    const name = try T.allocator.alloc(u8, 65536);
    defer T.allocator.free(name);
    try T.expectError(error.RequestTooLong, x11.req.internAtom(&sink.writer, name, false));

    var small: [6]u8 = undefined;
    var w: std.Io.Writer = .fixed(&small);
    try T.expectError(error.WriteFailed, x11.req.mapWindow(&w, 1));
}

test "the event builders carry their fields" {
    const cm = x11.clientMessageEvent(0x11223344, 0x55, .{ 1, 2, 3, 4, 5 });
    try T.expectEqual(@as(u8, 33), cm[0]);
    try T.expectEqual(@as(u8, 32), cm[1]);
    const ev = x11.decodeEvent(&cm);
    try T.expectEqual(@as(u32, 0x11223344), ev.client_message.window);
    try T.expectEqual(@as(u32, 0x55), ev.client_message.type);
    try T.expectEqual(@as(u32, 4), std.mem.readInt(u32, ev.client_message.data[12..16], .little));

    const ex = x11.decodeEvent(&x11.exposeEvent(3, 1, 2, 30, 40, 0));
    try T.expectEqual(@as(u32, 3), ex.expose.window);
    try T.expectEqual(@as(u16, 40), ex.expose.height);
    try T.expectEqual(@as(u16, 0), ex.expose.count);
}

test "setup request is the byte order, protocol 11.0 and the padded authorisation" {
    var w: std.Io.Writer.Allocating = .init(T.allocator);
    defer w.deinit();
    try x11.writeSetupRequest(&w.writer, mit, cookie_a);
    const b = w.written();
    try T.expectEqualSlices(u8, &.{ 'l', 0, 11, 0, 0, 0, 18, 0, 16, 0, 0, 0 }, b[0..12]);
    try T.expectEqual(@as(usize, 12 + 20 + 16), b.len); // name padded 18 -> 20
    try T.expectEqualStrings(mit, b[12..30]);
    try T.expectEqualStrings(cookie_a, b[32..48]);

    var empty: std.Io.Writer.Allocating = .init(T.allocator);
    defer empty.deinit();
    try x11.writeSetupRequest(&empty.writer, "", "");
    try T.expectEqual(@as(usize, 12), empty.written().len);
}

// ---------------------------------------------------------------- decoders

fn event32(code: u8) [32]u8 {
    var e: [32]u8 = @splat(0);
    e[0] = code;
    return e;
}

test "events decode from their wire offsets" {
    var e = event32(22);
    std.mem.writeInt(u32, e[4..8], 1, .little);
    std.mem.writeInt(u32, e[8..12], 2, .little);
    std.mem.writeInt(i16, e[16..18], -5, .little);
    std.mem.writeInt(i16, e[18..20], 6, .little);
    std.mem.writeInt(u16, e[20..22], 640, .little);
    std.mem.writeInt(u16, e[22..24], 480, .little);
    const c = x11.decodeEvent(&e).configure;
    try T.expectEqual(@as(u32, 2), c.window);
    try T.expectEqual(@as(i16, -5), c.x);
    try T.expectEqual(@as(i16, 6), c.y);
    try T.expectEqual(@as(u16, 640), c.width);
    try T.expectEqual(@as(u16, 480), c.height);

    var d = event32(17);
    std.mem.writeInt(u32, d[8..12], 9, .little);
    try T.expectEqual(@as(u32, 9), x11.decodeEvent(&d).destroy.window);
    var m = event32(19);
    std.mem.writeInt(u32, m[8..12], 10, .little);
    try T.expectEqual(@as(u32, 10), x11.decodeEvent(&m).map.window);
    var u = event32(18);
    std.mem.writeInt(u32, u[8..12], 11, .little);
    try T.expectEqual(@as(u32, 11), x11.decodeEvent(&u).unmap.window);

    var p = event32(28);
    std.mem.writeInt(u32, p[4..8], 12, .little);
    std.mem.writeInt(u32, p[8..12], 23, .little);
    p[16] = 1;
    const prop = x11.decodeEvent(&p).property;
    try T.expectEqual(@as(u32, 12), prop.window);
    try T.expectEqual(@as(u32, 23), prop.atom);
    try T.expect(prop.deleted);

    try T.expectEqual(@as(u8, 21), x11.decodeEvent(&event32(21)).other);

    var k = event32(2);
    k[1] = 38;
    std.mem.writeInt(u32, k[4..8], 1234, .little);
    std.mem.writeInt(u32, k[12..16], 77, .little);
    std.mem.writeInt(u16, k[28..30], 0x0011, .little);
    const kd = x11.decodeEvent(&k).key;
    try T.expect(kd.press and kd.keycode == 38 and kd.time == 1234 and kd.window == 77 and kd.state == 0x11);
    k[0] = 3 | 0x80;
    try T.expect(!x11.decodeEvent(&k).key.press);

    var fo = event32(10);
    fo[1] = 3;
    fo[8] = 1;
    std.mem.writeInt(u32, fo[4..8], 9, .little);
    const fd = x11.decodeEvent(&fo).focus;
    try T.expect(!fd.focus_in and fd.window == 9 and fd.detail == 3 and fd.mode == 1);
    fo[0] = 9;
    try T.expect(x11.decodeEvent(&fo).focus.focus_in);

    var ext = event32(0x80 | 87);
    ext[1] = 1;
    const ed = x11.decodeEvent(&ext).extension;
    try T.expect(ed.code == 87 and ed.kind == 1);
    // SendEvent sets the high bit of the code; it does not change the kind.
    var sent = event32(12 | 0x80);
    std.mem.writeInt(u32, sent[4..8], 5, .little);
    try T.expectEqual(@as(u32, 5), x11.decodeEvent(&sent).expose.window);
}

test "packets are cut from the stream by their own length" {
    // Nothing until the 32-byte header is there.
    try T.expect(x11.packetLen(&@as([31]u8, @splat(0))) == null);
    try T.expect(x11.parsePacket(&@as([31]u8, @splat(0))) == null);

    var err = event32(0);
    err[1] = 3;
    std.mem.writeInt(u16, err[2..4], 0x1234, .little);
    std.mem.writeInt(u32, err[4..8], 0xdead, .little);
    std.mem.writeInt(u16, err[8..10], 7, .little);
    err[10] = 14;
    const pe = x11.parsePacket(&err).?;
    try T.expectEqual(@as(usize, 32), pe.len);
    try T.expectEqual(x11.XError{ .code = 3, .seq = 0x1234, .resource = 0xdead, .minor = 7, .major = 14 }, pe.packet.err);

    // A reply with 2 extra words is 40 bytes and is incomplete until all are there.
    var reply: [40]u8 = @splat(0);
    reply[0] = 1;
    reply[1] = 32;
    std.mem.writeInt(u16, reply[2..4], 77, .little);
    std.mem.writeInt(u32, reply[4..8], 2, .little);
    try T.expectEqual(@as(usize, 40), x11.packetLen(reply[0..32]).?);
    try T.expect(x11.parsePacket(reply[0..39]) == null);
    const pr = x11.parsePacket(&reply).?;
    try T.expectEqual(@as(usize, 40), pr.len);
    try T.expectEqual(@as(u16, 77), pr.packet.reply.seq);
    try T.expectEqual(@as(usize, 40), pr.packet.reply.bytes.len);

    // A generic event (35) has its extra words too, and is an event that keeps the whole packet.
    var gen: [36]u8 = @splat(0);
    gen[0] = 35;
    std.mem.writeInt(u32, gen[4..8], 1, .little);
    const pg = x11.parsePacket(&gen).?;
    try T.expectEqual(@as(usize, 36), pg.len);
    try T.expectEqual(@as(usize, 36), pg.packet.event.generic.bytes.len);

    // Two packets back to back.
    var two: [64]u8 = undefined;
    @memcpy(two[0..32], &err);
    @memcpy(two[32..64], &event32(12));
    const first = x11.parsePacket(&two).?;
    const second = x11.parsePacket(two[first.len..]).?;
    try T.expectEqual(@as(u32, 0), second.packet.event.expose.window);
}

pub const ScreenSpec = struct { root: u32, root_visual: u32, depth: u8, width: u16, height: u16, depths: []const u16 };

/// A setup reply with the given screens; `depths` is the visual count of each depth of a screen.
pub fn setupReply(a: std.mem.Allocator, screens: []const ScreenSpec) ![]u8 {
    var w: std.Io.Writer.Allocating = .init(a);
    errdefer w.deinit();
    const wr = &w.writer;
    try wr.writeAll(&.{ 1, 0, 11, 0, 0, 0, 0, 0 });
    for ([_]u32{ 11000000, 0x400000, 0x1fffff, 256 }) |v| try wr.writeInt(u32, v, .little);
    try wr.writeInt(u16, 5, .little); // vendor "Xtest"
    try wr.writeInt(u16, 65535, .little);
    try wr.writeAll(&.{ @intCast(screens.len), 2, 0, 0, 32, 0, 8, 255 });
    try wr.writeAll(&.{ 0, 0, 0, 0 });
    try wr.writeAll("Xtest\x00\x00\x00");
    try wr.splatByteAll(0, 16); // two pixmap formats
    for (screens) |s| {
        try wr.writeInt(u32, s.root, .little);
        try wr.splatByteAll(0, 16); // colormap, white, black, input masks
        try wr.writeInt(u16, s.width, .little);
        try wr.writeInt(u16, s.height, .little);
        try wr.splatByteAll(0, 8); // mm sizes, min and max maps
        try wr.writeInt(u32, s.root_visual, .little);
        try wr.writeAll(&.{ 0, 0, s.depth, @intCast(s.depths.len) });
        for (s.depths) |nvis| {
            try wr.writeAll(&.{ 24, 0 });
            try wr.writeInt(u16, nvis, .little);
            try wr.writeAll(&.{ 0, 0, 0, 0 });
            try wr.splatByteAll(0, @as(usize, nvis) * 24);
        }
    }
    const out = try w.toOwnedSlice();
    std.mem.writeInt(u16, out[6..8], @intCast((out.len - 8) / 4), .little);
    return out;
}

test "parseSetup reads the id range, keycodes and the chosen screen" {
    const bytes = try setupReply(T.allocator, &.{
        .{ .root = 0x100, .root_visual = 0x20, .depth = 24, .width = 1024, .height = 768, .depths = &.{ 0, 2, 1 } },
        .{ .root = 0x200, .root_visual = 0x30, .depth = 16, .width = 640, .height = 480, .depths = &.{} },
    });
    defer T.allocator.free(bytes);
    const s0 = (try x11.parseSetup(bytes, 0)).ok;
    try T.expectEqual(@as(u32, 0x400000), s0.resource_id_base);
    try T.expectEqual(@as(u32, 0x1fffff), s0.resource_id_mask);
    try T.expectEqual(@as(u16, 65535), s0.max_request_len);
    try T.expectEqual(@as(u8, 8), s0.min_keycode);
    try T.expectEqual(@as(u8, 255), s0.max_keycode);
    try T.expectEqual(@as(u32, 0x100), s0.root);
    try T.expectEqual(@as(u32, 0x20), s0.root_visual);
    try T.expectEqual(@as(u8, 24), s0.root_depth);
    try T.expectEqual(@as(u16, 1024), s0.width);
    // The second screen sits after the first one's depths and visuals.
    const s1 = (try x11.parseSetup(bytes, 1)).ok;
    try T.expectEqual(@as(u32, 0x200), s1.root);
    try T.expectEqual(@as(u32, 0x30), s1.root_visual);
    try T.expectEqual(@as(u16, 480), s1.height);
    try T.expectError(error.ProtocolError, x11.parseSetup(bytes, 2));
}

test "parseSetup: refused, authenticate, garbage and truncated replies" {
    try T.expectEqual(x11.SetupReply.refused, try x11.parseSetup(&.{ 0, 4, 11, 0, 0, 0, 1, 0, 'n', 'o', 'p', 'e' }, 0));
    try T.expectEqual(x11.SetupReply.refused, try x11.parseSetup(&.{ 2, 0, 0, 0, 0, 0, 0, 0 }, 0));
    try T.expectError(error.ProtocolError, x11.parseSetup(&.{ 7, 0, 0, 0, 0, 0, 0, 0 }, 0));
    try T.expectError(error.ProtocolError, x11.parseSetup(&.{ 1, 0, 0 }, 0));
    const bytes = try setupReply(T.allocator, &.{.{ .root = 1, .root_visual = 2, .depth = 24, .width = 3, .height = 4, .depths = &.{1} }});
    defer T.allocator.free(bytes);
    // Cut before the chosen screen's fixed part ends: a protocol error, never a read past the end.
    for ([_]usize{ 39, 60, 103 }) |n| {
        try T.expectError(error.ProtocolError, x11.parseSetup(bytes[0..n], 0));
    }
}

test "resource ids run through the mask and then run out" {
    try T.expectEqual(@as(?u32, 0x400000), x11.resourceId(0x400000, 0x1fffff, 0));
    try T.expectEqual(@as(?u32, 0x400005), x11.resourceId(0x400000, 0x1fffff, 5));
    // A mask that does not start at bit 0 shifts the counter.
    try T.expectEqual(@as(?u32, 0x20000000 | (3 << 4)), x11.resourceId(0x20000000, 0xf0, 3));
    try T.expectEqual(@as(?u32, 0x20000000 | (15 << 4)), x11.resourceId(0x20000000, 0xf0, 15));
    try T.expectEqual(@as(?u32, null), x11.resourceId(0x20000000, 0xf0, 16));
    try T.expectEqual(@as(?u32, null), x11.resourceId(0x20000000, 0, 0));
}

test "xftDpi reads the setting from resource database text" {
    try T.expectEqual(@as(?f32, 144), x11.xftDpi("Xft.dpi:\t144\n"));
    try T.expectEqual(@as(?f32, 120), x11.xftDpi("*foreground: red\nXft.antialias: 1\nXft.dpi: 120\r\nXft.hinting: 1\n"));
    try T.expectEqual(@as(?f32, 110.5), x11.xftDpi("Xft*dpi:110.5"));
    try T.expectEqual(@as(?f32, 200), x11.xftDpi("Xft.dpi: 96\nXft.dpi: 200\n"));
    try T.expectEqual(@as(?f32, null), x11.xftDpi(""));
    try T.expectEqual(@as(?f32, null), x11.xftDpi("Xft.dpi: abc\nXft.dpi: -5\nXft.dpi: 0\nXft.dpiX: 7\nno colon here\n"));
    try T.expectEqual(@as(?f32, 96), x11.xftDpi("Xft.dpi: abc\nXft.dpi: 96"));
}

// ---------------------------------------------------------------- against Xvfb

const no_auth: x11.Options = .{ .authority_file = "/nonexistent/Xauthority" };

fn connectTo(srv: *const xt.Server) !x11.Conn {
    var o = no_auth;
    o.display = srv.display();
    return x11.Conn.connect(T.allocator, o);
}

test "connect to Xvfb: setup, ids, geometry of the root and the unused-file case" {
    var srv = try xt.Server.start(.{});
    defer srv.stop();
    var c = try connectTo(&srv);
    defer c.deinit();
    try T.expectEqual(@as(u16, 1024), c.setup.width);
    try T.expectEqual(@as(u16, 768), c.setup.height);
    try T.expectEqual(@as(u8, 24), c.setup.root_depth);
    try T.expect(c.setup.min_keycode >= 8 and c.setup.max_keycode > c.setup.min_keycode);
    const g = try c.geometry(c.setup.root);
    try T.expectEqual(@as(u16, 1024), g.width);
    try T.expectEqual(@as(u16, 768), g.height);
    const first = try c.allocId();
    const second = try c.allocId();
    try T.expect(first != second);
    try T.expectEqual(c.setup.resource_id_base, first & ~c.setup.resource_id_mask);
}

test "a window made through the client has the geometry asked for and reports its configure" {
    var srv = try xt.Server.start(.{});
    defer srv.stop();
    var c = try connectTo(&srv);
    defer c.deinit();
    const id = try c.allocId();
    try c.createWindow(.{ .id = id, .parent = c.setup.root, .x = 10, .y = 20, .width = 300, .height = 200, .attrs = .{ .background_pixel = 0, .event_mask = x11.mask.structure_notify } });
    try c.sync();
    const g = try c.geometry(id);
    try T.expectEqual(x11.Geometry{ .x = 10, .y = 20, .width = 300, .height = 200, .depth = 24 }, g);
    try c.configureWindow(id, .{ .width = 320, .height = 240 });
    try c.sync();
    const ev = c.nextEvent().?;
    try T.expectEqual(@as(u32, id), ev.configure.window);
    try T.expectEqual(@as(u16, 320), ev.configure.width);
    try T.expectEqual(@as(u16, 240), ev.configure.height);
    try T.expect(!c.hasEvents());
    try c.mapWindow(id);
    try c.sync();
    var saw_map = false;
    while (c.nextEvent()) |e| if (e == .map and e.map.window == id) {
        saw_map = true;
    };
    try T.expect(saw_map);
    try c.changeWindowAttributes(id, .{ .override_redirect = true });
    try c.destroyWindow(id);
    try c.sync();
    var saw_destroy = false;
    while (c.nextEvent()) |e| if (e == .destroy and e.destroy.window == id) {
        saw_destroy = true;
    };
    try T.expect(saw_destroy);
}

test "atoms intern in one pipelined round trip and properties round trip" {
    var srv = try xt.Server.start(.{});
    defer srv.stop();
    var c = try connectTo(&srv);
    defer c.deinit();
    var atoms: [3]u32 = undefined;
    try c.internAtoms(&.{ "WGZ_TEST_A", "WGZ_TEST_B", "WGZ_TEST_A" }, &atoms);
    try T.expect(atoms[0] != atoms[1]);
    try T.expectEqual(atoms[0], atoms[2]);

    const id = try c.allocId();
    try c.createWindow(.{ .id = id, .parent = c.setup.root, .width = 10, .height = 10 });
    try c.changeProperty(id, atoms[0], x11.atom.STRING, 8, .replace, "hello");
    try c.changeProperty(id, atoms[0], x11.atom.STRING, 8, .append, ", world");
    const p = try c.property(id, atoms[0]);
    defer T.allocator.free(p.value);
    try T.expectEqual(x11.atom.STRING, p.type);
    try T.expectEqual(@as(u8, 8), p.format);
    try T.expectEqualStrings("hello, world", p.value);

    const words = [_]u32{ 1, 0xdeadbeef };
    try c.changeProperty(id, atoms[1], x11.atom.CARDINAL, 32, .replace, std.mem.sliceAsBytes(&words));
    const q = try c.property(id, atoms[1]);
    defer T.allocator.free(q.value);
    try T.expectEqual(@as(u8, 32), q.format);
    try T.expectEqual(@as(usize, 8), q.value.len);
    try T.expectEqual(@as(u32, 0xdeadbeef), std.mem.readInt(u32, q.value[4..8], .little));

    var unset: [1]u32 = undefined;
    try c.internAtoms(&.{"WGZ_TEST_UNSET"}, &unset);
    const none = try c.property(id, unset[0]);
    defer T.allocator.free(none.value);
    try T.expectEqual(@as(u32, 0), none.type);
    try T.expectEqual(@as(usize, 0), none.value.len);
}

test "a property larger than the read buffer arrives whole, and one larger than a request is refused" {
    var srv = try xt.Server.start(.{});
    defer srv.stop();
    var c = try connectTo(&srv);
    defer c.deinit();
    const id = try c.allocId();
    try c.createWindow(.{ .id = id, .parent = c.setup.root, .width = 10, .height = 10 });
    var name: [1]u32 = undefined;
    try c.internAtoms(&.{"WGZ_BIG"}, &name);
    const data = try T.allocator.alloc(u8, 200_000);
    defer T.allocator.free(data);
    for (data, 0..) |*b, i| b.* = @truncate(i *% 31);
    try c.changeProperty(id, name[0], x11.atom.STRING, 8, .replace, data);
    const p = try c.property(id, name[0]);
    defer T.allocator.free(p.value);
    try T.expectEqualSlices(u8, data, p.value);

    const too_big = try T.allocator.alloc(u8, 300_000);
    defer T.allocator.free(too_big);
    try T.expectError(error.RequestTooLong, c.changeProperty(id, name[0], x11.atom.STRING, 8, .replace, too_big));
    // The failed request left nothing behind: the connection still works.
    try c.sync();
}

test "an error for a request with a reply is RequestFailed with the details; others surface at sync" {
    var srv = try xt.Server.start(.{});
    defer srv.stop();
    var c = try connectTo(&srv);
    defer c.deinit();
    try T.expectError(error.RequestFailed, c.geometry(0x7777777));
    try T.expectEqual(@as(u8, 9), c.last_error.?.code); // BadDrawable
    try T.expectEqual(@as(u32, 0x7777777), c.last_error.?.resource);
    try T.expectEqual(@as(u8, 14), c.last_error.?.major); // GetGeometry

    try c.destroyWindow(0x7777777);
    try c.mapWindow(0x7777778);
    try T.expectError(error.RequestFailed, c.sync());
    try T.expectEqual(@as(u8, 3), c.last_error.?.code); // BadWindow
    try T.expectEqual(@as(u32, 0x7777777), c.last_error.?.resource); // the first of the two
    try c.sync(); // the error was taken
}

test "a request's error is its own even when another error came first: RequestFailed at once, not a timeout" {
    var srv = try xt.Server.start(.{});
    defer srv.stop();
    var o = no_auth;
    o.display = srv.display();
    o.timeout_ms = 3000;
    var c = try x11.Conn.connect(T.allocator, o);
    defer c.deinit();
    // An error nobody waits for, then two failing requests with replies pipelined: all three errors may arrive in one read.
    try c.mapWindow(0x7777771);
    const first = try c.request(x11.req.getGeometry, .{@as(u32, 0x7777772)});
    const second = try c.request(x11.req.getGeometry, .{@as(u32, 0x7777773)});
    try T.expectError(error.RequestFailed, c.awaitReply(first));
    try T.expectEqual(@as(u32, 0x7777772), c.last_error.?.resource);
    try T.expectError(error.RequestFailed, c.awaitReply(second));
    try T.expectEqual(@as(u32, 0x7777773), c.last_error.?.resource);
    // Many more that nobody waits for are not kept without bound, and do not crowd out an awaited request's own.
    for (0..100) |i| try c.mapWindow(0x7700000 + @as(u32, @intCast(i)));
    try T.expectError(error.RequestFailed, c.geometry(0x7777774));
    try T.expectEqual(@as(u32, 0x7777774), c.last_error.?.resource);
    try T.expect(c.errors.items.len <= 64);
    // The first one nobody waited for still surfaces at sync.
    try T.expectError(error.RequestFailed, c.sync());
    try T.expectEqual(@as(u32, 0x7777771), c.last_error.?.resource);
    try c.sync();
}

test "a reply nobody waits for is dropped once a later one is awaited" {
    var srv = try xt.Server.start(.{});
    defer srv.stop();
    var c = try connectTo(&srv);
    defer c.deinit();
    _ = try c.request(x11.req.getInputFocus, .{});
    _ = try c.geometry(c.setup.root);
    try T.expectEqual(@as(usize, 0), c.replies.items.len);
}

test "a GetProperty reply that claims more value than it carries is ProtocolError, not a read past it" {
    var f = try Fake.start();
    defer f.stop();
    const setup = try setupReply(T.allocator, &.{.{ .root = 0x100, .root_visual = 0x20, .depth = 24, .width = 100, .height = 50, .depths = &.{} }});
    defer T.allocator.free(setup);
    // Request 1's reply, sent with the setup: format 8, 100 bytes of value said, no additional data.
    var reply: [32]u8 = @splat(0);
    reply[0] = 1;
    reply[1] = 8;
    std.mem.writeInt(u16, reply[2..4], 1, .little);
    std.mem.writeInt(u32, reply[8..12], x11.atom.STRING, .little);
    std.mem.writeInt(u32, reply[16..20], 100, .little);
    const bytes = try std.mem.concat(T.allocator, u8, &.{ setup, &reply });
    defer T.allocator.free(bytes);
    var done = std.atomic.Value(bool).init(false);
    const t = try std.Thread.spawn(.{}, serveHold, .{ &f, bytes, &done });
    defer t.join();
    defer done.store(true, .release);
    var c = try x11.Conn.connect(T.allocator, fakeOptions(&f));
    defer c.deinit();
    try T.expectError(error.ProtocolError, c.property(0x100, x11.atom.WM_NAME));
}

test "SendEvent to a window delivers to the client that made it, and the connection is a stream of events" {
    var srv = try xt.Server.start(.{});
    defer srv.stop();
    var owner = try connectTo(&srv);
    defer owner.deinit();
    var sender = try connectTo(&srv);
    defer sender.deinit();
    const id = try owner.allocId();
    try owner.createWindow(.{ .id = id, .parent = owner.setup.root, .width = 10, .height = 10 });
    try owner.sync();
    const ev = x11.exposeEvent(id, 0, 0, 10, 10, 0);
    try sender.sendEvent(id, false, 0, &ev);
    try sender.sync();
    try T.expect(owner.nextEvent() == null);
    try owner.poll();
    const got = owner.nextEvent().?;
    try T.expectEqual(id, got.expose.window);
    try T.expect(owner.nextEvent() == null);
}

test "the first of several events is delivered in order and the queue drains" {
    var srv = try xt.Server.start(.{});
    defer srv.stop();
    var owner = try connectTo(&srv);
    defer owner.deinit();
    var sender = try connectTo(&srv);
    defer sender.deinit();
    const id = try owner.allocId();
    try owner.createWindow(.{ .id = id, .parent = owner.setup.root, .width = 10, .height = 10 });
    try owner.sync();
    for (0..100) |i| {
        const ev = x11.exposeEvent(id, @intCast(i), 0, 1, 1, 0);
        try sender.sendEvent(id, false, 0, &ev);
    }
    try sender.sync();
    var n: u16 = 0;
    var deadline: usize = 0;
    while (n < 100 and deadline < 1000) : (deadline += 1) {
        try owner.poll();
        while (owner.nextEvent()) |e| {
            try T.expectEqual(n, e.expose.x);
            n += 1;
        }
        if (n < 100) std.Io.sleep(T.io, .fromMilliseconds(2), .awake) catch {};
    }
    try T.expectEqual(@as(u16, 100), n);
}

test "a server that is killed is ConnectionClosed, for a reply, for poll and for flush" {
    var srv = try xt.Server.start(.{});
    defer srv.stop();
    var c = try connectTo(&srv);
    defer c.deinit();
    const id = try c.allocId();
    try c.createWindow(.{ .id = id, .parent = c.setup.root, .width = 10, .height = 10, .attrs = .{ .event_mask = x11.mask.structure_notify } });
    try c.sync();
    try c.configureWindow(id, .{ .width = 20 });
    try c.sync();
    srv.crash();
    // What arrived before the hang-up is still there.
    try T.expectError(error.ConnectionClosed, c.poll());
    try T.expect(c.nextEvent() != null);
    try T.expectError(error.ConnectionClosed, c.poll());
    try T.expectError(error.ConnectionClosed, c.sync());
    try c.destroyWindow(id);
    try T.expectError(error.ConnectionClosed, c.flush());
}

test "a server killed while a reply is awaited is ConnectionClosed, not a hang" {
    var srv = try xt.Server.start(.{});
    defer srv.stop();
    var c = try connectTo(&srv);
    defer c.deinit();
    srv.crash();
    try T.expectError(error.ConnectionClosed, c.geometry(c.setup.root));
}

test "connect to a display with nothing behind it is ConnectFailed" {
    var o = no_auth;
    o.display = ":65000";
    try T.expectError(error.ConnectFailed, x11.Conn.connect(T.allocator, o));
    o.display = ":70000";
    try T.expectError(error.BadDisplay, x11.Conn.connect(T.allocator, o));
    o.display = "tcp/127.0.0.1:60000"; // port 66000 does not exist
    try T.expectError(error.ConnectFailed, x11.Conn.connect(T.allocator, o));
    o.display = "tcp/127.0.0.1:59000"; // nothing listens there
    o.timeout_ms = 2000;
    try T.expectError(error.ConnectFailed, x11.Conn.connect(T.allocator, o));
    o.display = "tcp/no-such-host.invalid:0";
    try T.expectError(error.ConnectFailed, x11.Conn.connect(T.allocator, o));
    const long_host: [300]u8 = @splat('h');
    var long_name: [310]u8 = undefined;
    o.display = try std.fmt.bufPrint(&long_name, "tcp/{s}:0", .{&long_host});
    try T.expectError(error.ConnectFailed, x11.Conn.connect(T.allocator, o));
}

test "DISPLAY unset is BadDisplay, and DISPLAY is what an empty option reads" {
    xt.clearDisplay();
    try T.expectError(error.BadDisplay, x11.Conn.connect(T.allocator, no_auth));
    var srv = try xt.Server.start(.{});
    defer srv.stop();
    xt.useDisplay(&srv);
    defer xt.clearDisplay();
    var c = try x11.Conn.connect(T.allocator, no_auth);
    defer c.deinit();
    try T.expectEqual(@as(u16, 1024), c.setup.width);
}

test "the screen of the display name is the one the setup describes" {
    var srv = try xt.Server.start(.{});
    defer srv.stop();
    var name_buf: [24]u8 = undefined;
    var o = no_auth;
    o.display = try std.fmt.bufPrint(&name_buf, "{s}.0", .{srv.display()});
    var c = try x11.Conn.connect(T.allocator, o);
    c.deinit();
    o.display = try std.fmt.bufPrint(&name_buf, "{s}.1", .{srv.display()});
    try T.expectError(error.ProtocolError, x11.Conn.connect(T.allocator, o));
}

test "TCP: Xvfb listening on a port is reached by loopback address and by name" {
    var srv = try xt.Server.start(.{ .tcp = true });
    defer srv.stop();
    var name_buf: [32]u8 = undefined;
    var o = no_auth;
    o.display = try std.fmt.bufPrint(&name_buf, "127.0.0.1{s}", .{srv.display()});
    var c = try x11.Conn.connect(T.allocator, o);
    defer c.deinit();
    try T.expectEqual(@as(u16, 1024), c.setup.width);
    var name_buf2: [32]u8 = undefined;
    o.display = try std.fmt.bufPrint(&name_buf2, "tcp/localhost{s}", .{srv.display()});
    var d = try x11.Conn.connect(T.allocator, o);
    d.deinit();
    // The abstract socket and the TCP port are the one server.
    const g = try c.geometry(c.setup.root);
    try T.expectEqual(@as(u16, 1024), g.width);
}

test "the abstract socket is reached directly, and a path socket that is not there is ConnectFailed" {
    var srv = try xt.Server.start(.{});
    defer srv.stop();
    var path_buf: [32]u8 = undefined;
    var o = no_auth;
    o.display = srv.display();
    o.address = .{ .abstract = x11.unixPath(&path_buf, srv.number) };
    var c = try x11.Conn.connect(T.allocator, o);
    c.deinit();
    o.address = .{ .unix = "/nonexistent/X0" };
    try T.expectError(error.ConnectFailed, x11.Conn.connect(T.allocator, o));
    const long_path: [200]u8 = @splat('x');
    o.address = .{ .unix = &long_path };
    try T.expectError(error.ConnectFailed, x11.Conn.connect(T.allocator, o));
}

// ---------------------------------------------------------------- cookies

/// A scratch directory under the build's cache, and `xauth` to write authority files in it.
const Scratch = struct {
    tmp: T.TmpDir,

    fn init() Scratch {
        return .{ .tmp = T.tmpDir(.{}) };
    }
    fn deinit(self: *Scratch) void {
        self.tmp.cleanup();
    }
    fn path(self: *const Scratch, buf: []u8, name: []const u8) []const u8 {
        return std.fmt.bufPrint(buf, ".zig-cache/tmp/{s}/{s}", .{ self.tmp.sub_path, name }) catch unreachable;
    }
    /// `xauth -f file add :number . cookie_hex`.
    fn xauthAdd(self: *const Scratch, name: []const u8, number: u16, cookie_hex: []const u8) !void {
        var pbuf: [128]u8 = undefined;
        var dbuf: [16]u8 = undefined;
        const argv = [_][]const u8{ "xauth", "-q", "-f", self.path(&pbuf, name), "add", try std.fmt.bufPrint(&dbuf, ":{d}", .{number}), ".", cookie_hex };
        const res = std.process.run(T.allocator, T.io, .{ .argv = &argv }) catch |e| {
            std.log.err("the cookie tests need xauth on PATH: {s}", .{@errorName(e)});
            return error.XauthUnavailable;
        };
        defer T.allocator.free(res.stdout);
        defer T.allocator.free(res.stderr);
        try T.expect(res.term.success());
    }
};

const hex_a = "00112233445566778899aabbccddeeff";
const hex_b = "ffeeddccbbaa99887766554433221100";

test "a cookie-protected server takes the cookie from the authority file xauth wrote" {
    var scratch = Scratch.init();
    defer scratch.deinit();
    var srv_path: [128]u8 = undefined;
    try scratch.xauthAdd("server", 0, hex_a);
    var srv = try xt.Server.start(.{ .auth_file = scratch.path(&srv_path, "server") });
    defer srv.stop();

    // The right cookie, for this display number, in the file.
    try scratch.xauthAdd("good", srv.number, hex_a);
    var good_path: [128]u8 = undefined;
    var o: x11.Options = .{ .display = srv.display(), .authority_file = scratch.path(&good_path, "good") };
    var c = try x11.Conn.connect(T.allocator, o);
    c.deinit();

    // A wrong cookie, no entry for the display, and no file at all are refused.
    try scratch.xauthAdd("bad", srv.number, hex_b);
    var bad_path: [128]u8 = undefined;
    o.authority_file = scratch.path(&bad_path, "bad");
    try T.expectError(error.AuthFailed, x11.Conn.connect(T.allocator, o));
    try scratch.xauthAdd("other", srv.number + 1, hex_a);
    var other_path: [128]u8 = undefined;
    o.authority_file = scratch.path(&other_path, "other");
    try T.expectError(error.AuthFailed, x11.Conn.connect(T.allocator, o));
    o.authority_file = "/nonexistent/Xauthority";
    try T.expectError(error.AuthFailed, x11.Conn.connect(T.allocator, o));

    // An explicit cookie needs no file.
    const raw = [_]u8{ 0x00, 0x11, 0x22, 0x33, 0x44, 0x55, 0x66, 0x77, 0x88, 0x99, 0xaa, 0xbb, 0xcc, 0xdd, 0xee, 0xff };
    o.cookie = &raw;
    var d = try x11.Conn.connect(T.allocator, o);
    d.deinit();
    o.cookie = "wrong-wrong-wrong";
    try T.expectError(error.AuthFailed, x11.Conn.connect(T.allocator, o));
}

test "XAUTHORITY and HOME name the authority file when none is given" {
    var scratch = Scratch.init();
    defer scratch.deinit();
    var srv_path: [128]u8 = undefined;
    try scratch.xauthAdd("server", 0, hex_a);
    var srv = try xt.Server.start(.{ .auth_file = scratch.path(&srv_path, "server") });
    defer srv.stop();
    try scratch.xauthAdd("client", srv.number, hex_a);
    var client_z: [160]u8 = undefined;
    var client_path: [128]u8 = undefined;
    const z = try std.fmt.bufPrintSentinel(&client_z, "{s}", .{scratch.path(&client_path, "client")}, 0);
    const saved_xauth = if (std.c.getenv("XAUTHORITY")) |p| try T.allocator.dupeSentinel(u8, std.mem.span(p), 0) else null;
    defer if (saved_xauth) |p| T.allocator.free(p);
    const saved_home = if (std.c.getenv("HOME")) |p| try T.allocator.dupeSentinel(u8, std.mem.span(p), 0) else null;
    defer if (saved_home) |p| T.allocator.free(p);
    defer xt.restoreEnv("XAUTHORITY", saved_xauth);
    defer xt.restoreEnv("HOME", saved_home);

    xt.setEnv("XAUTHORITY", z);
    var c = try x11.Conn.connect(T.allocator, .{ .display = srv.display() });
    c.deinit();

    // Without XAUTHORITY it is `$HOME/.Xauthority`; a HOME that has none, or none at all, means no cookie.
    xt.setEnv("XAUTHORITY", "");
    var home_buf: [160]u8 = undefined;
    const home_dir = try std.fmt.bufPrintSentinel(&home_buf, ".zig-cache/tmp/{s}", .{scratch.tmp.sub_path}, 0);
    try scratch.xauthAdd(".Xauthority", srv.number, hex_a);
    xt.setEnv("HOME", home_dir);
    var d = try x11.Conn.connect(T.allocator, .{ .display = srv.display() });
    d.deinit();
    xt.setEnv("HOME", "/nonexistent");
    try T.expectError(error.AuthFailed, x11.Conn.connect(T.allocator, .{ .display = srv.display() }));
    xt.setEnv("HOME", "");
    try T.expectError(error.AuthFailed, x11.Conn.connect(T.allocator, .{ .display = srv.display() }));
}

// ---------------------------------------------------------------- fake servers

/// A listening abstract socket the test controls: a stand-in for a server that misbehaves.
pub const Fake = struct {
    fd: i32,
    name: [40]u8,
    name_len: usize,

    var counter = std.atomic.Value(u32).init(0);

    pub fn start() !Fake {
        var f: Fake = .{ .fd = -1, .name = undefined, .name_len = 0 };
        f.name_len = (try std.fmt.bufPrint(&f.name, "wgz-fake-x11-{d}-{d}", .{ linux.getpid(), counter.fetchAdd(1, .monotonic) })).len;
        const rc = linux.socket(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.CLOEXEC, 0);
        try T.expectEqual(linux.E.SUCCESS, linux.errno(rc));
        f.fd = @intCast(rc);
        var sa: linux.sockaddr.un = .{ .path = @splat(0) };
        @memcpy(sa.path[1..][0..f.name_len], f.name[0..f.name_len]);
        try T.expectEqual(linux.E.SUCCESS, linux.errno(linux.bind(f.fd, @ptrCast(&sa), @intCast(3 + f.name_len))));
        try T.expectEqual(linux.E.SUCCESS, linux.errno(linux.listen(f.fd, 4)));
        return f;
    }

    pub fn stop(self: *Fake) void {
        _ = linux.close(self.fd);
    }

    pub fn address(self: *const Fake) x11.Address {
        return .{ .abstract = self.name[0..self.name_len] };
    }

    /// Accepts one connection and, if `reply` is given, reads the setup request and writes it back; then closes.
    fn serveOne(self: *Fake, reply: ?[]const u8) void {
        const rc = linux.accept(self.fd, null, null);
        if (linux.errno(rc) != .SUCCESS) return;
        const conn: i32 = @intCast(rc);
        defer _ = linux.close(conn);
        if (reply) |bytes| {
            var buf: [256]u8 = undefined;
            _ = linux.read(conn, &buf, buf.len);
            _ = linux.write(conn, bytes.ptr, bytes.len);
        }
    }
};

/// Accepts one connection, answers the setup request with `reply`, and then neither reads nor writes until `done`.
fn serveHold(f: *Fake, reply: []const u8, done: *std.atomic.Value(bool)) void {
    const rc = linux.accept(f.fd, null, null);
    if (linux.errno(rc) != .SUCCESS) return;
    const conn: i32 = @intCast(rc);
    defer _ = linux.close(conn);
    var buf: [256]u8 = undefined;
    _ = linux.read(conn, &buf, buf.len);
    _ = linux.write(conn, reply.ptr, reply.len);
    while (!done.load(.acquire)) std.Io.sleep(T.io, .fromMilliseconds(5), .awake) catch {};
}

pub fn fakeOptions(f: *const Fake) x11.Options {
    return .{ .display = ":0", .authority_file = "/nonexistent/Xauthority", .address = f.address(), .timeout_ms = 300 };
}

test "a server that accepts and hangs up is ConnectionClosed" {
    var f = try Fake.start();
    defer f.stop();
    const t = try std.Thread.spawn(.{}, Fake.serveOne, .{ &f, null });
    defer t.join();
    try T.expectError(error.ConnectionClosed, x11.Conn.connect(T.allocator, fakeOptions(&f)));
}

test "a server that never answers is a Timeout, not a hang" {
    var f = try Fake.start();
    defer f.stop();
    // Nobody accepts: the connection waits in the backlog and the setup request gets no reply.
    try T.expectError(error.Timeout, x11.Conn.connect(T.allocator, fakeOptions(&f)));
}

test "a server that does not speak X11 is a ProtocolError" {
    var f = try Fake.start();
    defer f.stop();
    const t = try std.Thread.spawn(.{}, Fake.serveOne, .{ &f, @as(?[]const u8, &.{ 'H', 'T', 'T', 'P', 0, 0, 0, 0 }) });
    defer t.join();
    try T.expectError(error.ProtocolError, x11.Conn.connect(T.allocator, fakeOptions(&f)));
}

test "a refusal is AuthFailed, and an authenticate request too" {
    for ([_]u8{ 0, 2 }) |status| {
        var f = try Fake.start();
        defer f.stop();
        const reply = [_]u8{ status, 4, 11, 0, 0, 0, 1, 0, 'n', 'o', 'p', 'e' };
        const t = try std.Thread.spawn(.{}, Fake.serveOne, .{ &f, @as(?[]const u8, &reply) });
        defer t.join();
        try T.expectError(error.AuthFailed, x11.Conn.connect(T.allocator, fakeOptions(&f)));
    }
}

test "a good setup from a fake, then silence: a reply wait times out; a hang-up ends it" {
    var f = try Fake.start();
    defer f.stop();
    const setup = try setupReply(T.allocator, &.{.{ .root = 0x100, .root_visual = 0x20, .depth = 24, .width = 100, .height = 50, .depths = &.{1} }});
    defer T.allocator.free(setup);
    const t = try std.Thread.spawn(.{}, Fake.serveOne, .{ &f, @as(?[]const u8, setup) });
    var c = try x11.Conn.connect(T.allocator, fakeOptions(&f));
    defer c.deinit();
    t.join(); // the fake closed its end after the setup
    try T.expectEqual(@as(u32, 0x100), c.setup.root);
    try T.expectError(error.ConnectionClosed, c.geometry(c.setup.root));
}

test "a fake server listening at a path is reached through Address.unix" {
    var scratch = Scratch.init();
    defer scratch.deinit();
    var pbuf: [128]u8 = undefined;
    const path = scratch.path(&pbuf, "sock");
    var sa: linux.sockaddr.un = .{ .path = @splat(0) };
    @memcpy(sa.path[0..path.len], path);
    const rc = linux.socket(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.CLOEXEC, 0);
    try T.expectEqual(linux.E.SUCCESS, linux.errno(rc));
    var f: Fake = .{ .fd = @intCast(rc), .name = undefined, .name_len = 0 };
    defer f.stop();
    try T.expectEqual(linux.E.SUCCESS, linux.errno(linux.bind(f.fd, @ptrCast(&sa), @intCast(2 + path.len + 1))));
    try T.expectEqual(linux.E.SUCCESS, linux.errno(linux.listen(f.fd, 4)));
    const setup = try setupReply(T.allocator, &.{.{ .root = 0x100, .root_visual = 0x20, .depth = 24, .width = 100, .height = 50, .depths = &.{} }});
    defer T.allocator.free(setup);
    const t = try std.Thread.spawn(.{}, Fake.serveOne, .{ &f, @as(?[]const u8, setup) });
    defer t.join();
    var o = fakeOptions(&f);
    o.address = .{ .unix = path };
    var c = try x11.Conn.connect(T.allocator, o);
    c.deinit();
}

test "a server that stops reading makes a full send buffer a Timeout, and a shut-down socket is ConnectionClosed on flush" {
    var f = try Fake.start();
    defer f.stop();
    const setup = try setupReply(T.allocator, &.{.{ .root = 0x100, .root_visual = 0x20, .depth = 24, .width = 100, .height = 50, .depths = &.{} }});
    defer T.allocator.free(setup);
    var done = std.atomic.Value(bool).init(false);
    const t = try std.Thread.spawn(.{}, serveHold, .{ &f, setup, &done });
    defer t.join();
    defer done.store(true, .release);
    var c = try x11.Conn.connect(T.allocator, fakeOptions(&f));
    defer c.deinit();
    const chunk = try T.allocator.alloc(u8, 200_000);
    defer T.allocator.free(chunk);
    @memset(chunk, 'x');
    for (0..8) |_| try c.changeProperty(0x100, 39, 31, 8, .replace, chunk);
    try T.expectError(error.Timeout, c.flush());
    // A request cut off mid-way leaves the stream out of step with the server: the connection is done.
    try c.destroyWindow(1);
    try T.expectError(error.ConnectionClosed, c.flush());
    try T.expectError(error.ConnectionClosed, c.poll());

    // After our own half of the socket is shut down, sending fails at once.
    _ = linux.shutdown(c.fd, 1);
    try c.destroyWindow(1);
    try T.expectError(error.ConnectionClosed, c.flush());
}

test "TCP over IPv6 loopback" {
    var srv = try xt.Server.start(.{ .tcp = true });
    defer srv.stop();
    var name_buf: [32]u8 = undefined;
    var o = no_auth;
    o.display = try std.fmt.bufPrint(&name_buf, "tcp/[::1]{s}", .{srv.display()});
    var c = try x11.Conn.connect(T.allocator, o);
    c.deinit();
}

test "every allocation failure while connecting with an authority file is OutOfMemory, and nothing leaks" {
    var srv = try xt.Server.start(.{});
    defer srv.stop();
    var scratch = Scratch.init();
    defer scratch.deinit();
    var file: std.Io.Writer.Allocating = .init(T.allocator);
    defer file.deinit();
    try x11.writeAuthEntry(&file.writer, .{ .family = x11.family.wild, .address = "", .number = "", .name = mit, .data = cookie_a });
    try scratch.tmp.dir.writeFile(T.io, .{ .sub_path = "Xauthority", .data = file.written() });
    var path_buf: [128]u8 = undefined;
    var index: usize = 0;
    while (true) : (index += 1) {
        var failing = T.FailingAllocator.init(T.allocator, .{ .fail_index = index });
        if (x11.Conn.connect(failing.allocator(), .{ .display = srv.display(), .authority_file = scratch.path(&path_buf, "Xauthority") })) |conn| {
            var c = conn;
            c.deinit();
        } else |e| try T.expectEqual(error.OutOfMemory, e);
        if (!failing.has_induced_failure) break;
    }
    try T.expect(index > 2);
}

/// Accepts one connection, answers the setup request with `reply` (when the client got as far as sending it) and holds until `done`.
fn serveReplyOnce(f: *Fake, reply: []const u8, done: *std.atomic.Value(bool)) void {
    const rc = linux.accept(f.fd, null, null);
    if (linux.errno(rc) != .SUCCESS) return;
    const conn: i32 = @intCast(rc);
    defer _ = linux.close(conn);
    var buf: [256]u8 = undefined;
    const n = linux.read(conn, &buf, buf.len);
    if (linux.errno(n) == .SUCCESS and n > 0) _ = linux.sendto(conn, reply.ptr, reply.len, linux.MSG.NOSIGNAL, null, 0);
    while (!done.load(.acquire)) std.Io.sleep(T.io, .fromMilliseconds(5), .awake) catch {};
}

test "every allocation failure while a generic event is read is OutOfMemory, and nothing leaks" {
    const setup = try setupReply(T.allocator, &.{.{ .root = 0x100, .root_visual = 0x20, .depth = 24, .width = 100, .height = 50, .depths = &.{} }});
    defer T.allocator.free(setup);
    var event: [32]u8 = @splat(0);
    event[0] = 35; // a generic event with no extra words
    event[1] = 130;
    const reply = try std.mem.concat(T.allocator, u8, &.{ setup, &event });
    defer T.allocator.free(reply);
    var index: usize = 0;
    while (true) : (index += 1) {
        var f = try Fake.start();
        defer f.stop();
        var done = std.atomic.Value(bool).init(false);
        const t = try std.Thread.spawn(.{}, serveReplyOnce, .{ &f, reply, &done });
        var failing = T.FailingAllocator.init(T.allocator, .{ .fail_index = index });
        if (x11.Conn.connect(failing.allocator(), fakeOptions(&f))) |conn| {
            var c = conn;
            c.poll() catch |e| try T.expectEqual(error.OutOfMemory, e);
            c.deinit();
        } else |e| try T.expectEqual(error.OutOfMemory, e);
        done.store(true, .release);
        _ = linux.shutdown(f.fd, 2); // frees the server if the client never came
        t.join();
        if (!failing.has_induced_failure) break;
    }
    try T.expect(index > 2);
}

// ---------------------------------------------------------------- the Xvfb helper's own failures

fn withXvfbEnv(value: [*:0]const u8, comptime body: fn () anyerror!void) !void {
    const saved = if (std.c.getenv("WGZ_XVFB")) |p| try T.allocator.dupeSentinel(u8, std.mem.span(p), 0) else null;
    defer if (saved) |p| T.allocator.free(p);
    defer xt.restoreEnv("WGZ_XVFB", saved);
    xt.setEnv("WGZ_XVFB", value);
    xt.quiet_failures.* = true;
    defer xt.quiet_failures.* = false;
    try body();
}

test "Xvfb that is not there, or exits without naming a display, fails the helper with an error" {
    const Missing = struct {
        fn run() !void {
            try T.expectError(error.XvfbUnavailable, xt.Server.start(.{}));
        }
    };
    try withXvfbEnv("/nonexistent/Xvfb", Missing.run);
    const Silent = struct {
        fn run() !void {
            try T.expectError(error.XvfbNoDisplay, xt.Server.start(.{}));
        }
    };
    try withXvfbEnv("true", Silent.run);
}
