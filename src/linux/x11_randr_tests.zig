//! Tests of the RANDR path behind `Metrics.refresh_ns`: request encoders, the refresh interval of a mode, and CRTC layouts on
//! bytes; a scripted server that has the extension, lacks it, is too old, has two displays, and loses a CRTC mid-read; then
//! the whole path against an Xvfb of the test's own, whose single mode reports no rate, with a mode of the test's own made to
//! have one.
const std = @import("std");
const linux = std.os.linux;
const input = @import("../input.zig");
const x11 = @import("x11.zig");
const randr = @import("x11_randr.zig");
const xtest_rig = @import("xtest_rig.zig");
const win = @import("window.zig");
const x11_tests = @import("x11_tests.zig");
const T = std.testing;

const opcode: u8 = 140;

fn encode(comptime enc: anytype, args: anytype) ![]u8 {
    var w: std.Io.Writer.Allocating = .init(T.allocator);
    errdefer w.deinit();
    try @call(.auto, enc, .{&w.writer} ++ args);
    return w.toOwnedSlice();
}

// ---------------------------------------------------------------- encoders

test "the requests encode to the protocol's layout" {
    const v = try encode(randr.req.queryVersion, .{ opcode, @as(u32, 1), @as(u32, 5) });
    defer T.allocator.free(v);
    try T.expectEqualSlices(u8, &.{ 140, 0, 3, 0, 1, 0, 0, 0, 5, 0, 0, 0 }, v);

    const s = try encode(randr.req.selectInput, .{ opcode, @as(u32, 0x1234), @as(u16, 7) });
    defer T.allocator.free(s);
    try T.expectEqualSlices(u8, &.{ 140, 4, 3, 0, 0x34, 0x12, 0, 0, 7, 0, 0, 0 }, s);

    const r = try encode(randr.req.getScreenResourcesCurrent, .{ opcode, @as(u32, 0x1234) });
    defer T.allocator.free(r);
    try T.expectEqualSlices(u8, &.{ 140, 25, 2, 0, 0x34, 0x12, 0, 0 }, r);

    const c = try encode(randr.req.getCrtcInfo, .{ opcode, @as(u32, 0x40), @as(u32, 0x99) });
    defer T.allocator.free(c);
    try T.expectEqualSlices(u8, &.{ 140, 20, 3, 0, 0x40, 0, 0, 0, 0x99, 0, 0, 0 }, c);

    const a = try encode(randr.req.addOutputMode, .{ opcode, @as(u32, 7), @as(u32, 9) });
    defer T.allocator.free(a);
    try T.expectEqualSlices(u8, &.{ 140, 18, 3, 0, 7, 0, 0, 0, 9, 0, 0, 0 }, a);

    const k = try encode(randr.req.setCrtcConfig, .{ opcode, @as(u32, 3), @as(u32, 5), @as(i16, -1), @as(i16, 2), @as(u32, 9), &[_]u32{ 7, 8 } });
    defer T.allocator.free(k);
    try T.expectEqualSlices(u8, &.{
        140, 21, 9, 0, 3, 0, 0, 0, 0, 0, 0, 0, 5, 0, 0, 0, 0xff, 0xff, 2, 0, 9, 0, 0, 0, 1, 0, 0, 0, 7, 0, 0, 0, 8, 0, 0, 0,
    }, k);
}

test "CreateMode carries the mode info and the name, padded to a word" {
    const m: randr.ModeInfo = .{ .id = 1, .width = 4, .height = 3, .dot_clock = 0x01020304, .h_total = 10, .v_total = 20, .flags = 0x10 };
    const b = try encode(randr.req.createMode, .{ opcode, @as(u32, 0x55), m, "abcde" });
    defer T.allocator.free(b);
    try T.expectEqual(@as(usize, 4 * (10 + 2)), b.len);
    try T.expectEqualSlices(u8, &.{ 140, 16, 12, 0, 0x55, 0, 0, 0 }, b[0..8]);
    try T.expectEqualSlices(u8, &.{ 4, 3, 2, 1 }, b[16..20]); // dot clock
    try T.expectEqual(@as(u16, 5), std.mem.readInt(u16, b[34..36], .little)); // name length
    try T.expectEqualStrings("abcde", b[40..45]);
    try T.expectEqual(@as(u8, 0), b[47]);
    const back = randr.ModeInfo.parse(b[8..40]);
    try T.expectEqual(m, back);

    const long: [300_000]u8 = @splat('x');
    try T.expectError(error.RequestTooLong, encode(randr.req.createMode, .{ opcode, @as(u32, 0x55), m, @as(([]const u8), &long) }));
}

test "versionOk wants 1.3 or later" {
    try T.expect(!randr.versionOk(1, 2));
    try T.expect(randr.versionOk(1, 3));
    try T.expect(randr.versionOk(1, 5));
    try T.expect(randr.versionOk(2, 0));
    try T.expect(!randr.versionOk(0, 9));
}

// ---------------------------------------------------------------- refresh intervals

const mode_1024: randr.ModeInfo = .{ .id = 5, .width = 1024, .height = 768, .dot_clock = 65_000_000, .h_total = 1344, .v_total = 806 };

test "a mode's refresh interval is its frame over the dot clock, in nanoseconds" {
    // 1344 * 806 / 65 MHz = 16.6656 ms, 60.0 Hz.
    try T.expectEqual(@as(u32, 16_665_600), mode_1024.refreshNs());
    var m = mode_1024;
    m.dot_clock = 148_500_000;
    m.h_total = 2200;
    m.v_total = 1125; // 1080p60: 60 Hz exactly
    try T.expectEqual(@as(u32, 16_666_667), m.refreshNs());
}

test "interlace doubles the rate the dot clock gives and double scan halves it" {
    var m = mode_1024;
    m.flags = randr.mode_flag.interlace;
    try T.expectEqual(@as(u32, 8_332_800), m.refreshNs());
    m.flags = randr.mode_flag.double_scan;
    try T.expectEqual(@as(u32, 33_331_200), m.refreshNs());
    m.flags = randr.mode_flag.interlace | randr.mode_flag.double_scan;
    try T.expectEqual(@as(u32, 16_665_600), m.refreshNs());
}

test "a mode with no dot clock or no totals, or a rate under 1 Hz, has an unknown interval" {
    var m = mode_1024;
    m.dot_clock = 0;
    try T.expectEqual(@as(u32, 0), m.refreshNs());
    m = mode_1024;
    m.h_total = 0;
    try T.expectEqual(@as(u32, 0), m.refreshNs());
    m = mode_1024;
    m.v_total = 0;
    try T.expectEqual(@as(u32, 0), m.refreshNs());
    m = mode_1024;
    m.dot_clock = 1000;
    try T.expectEqual(@as(u32, 0), m.refreshNs());
    // The largest totals and clock cannot overflow.
    m = .{ .dot_clock = std.math.maxInt(u32), .h_total = 65535, .v_total = 65535, .flags = randr.mode_flag.double_scan };
    try T.expectEqual(@as(u32, 0), m.refreshNs());
    m = .{ .dot_clock = std.math.maxInt(u32), .h_total = 1, .v_total = 1, .flags = randr.mode_flag.interlace };
    try T.expectEqual(@as(u32, 0), m.refreshNs()); // under a nanosecond: rounds to 0
}

// ---------------------------------------------------------------- replies as bytes

/// A `GetScreenResourcesCurrent` reply with `crtcs` and `modes` (and no outputs).
fn resourcesReply(crtcs: []const u32, outputs: []const u32, modes: []const randr.ModeInfo) ![]u8 {
    var w: std.Io.Writer.Allocating = .init(T.allocator);
    errdefer w.deinit();
    const wr = &w.writer;
    try wr.writeAll(&.{ 1, 0, 0, 0 });
    try wr.writeInt(u32, @intCast((crtcs.len + outputs.len) + modes.len * 8), .little);
    try wr.writeInt(u32, 0x1111, .little); // timestamp
    try wr.writeInt(u32, 0x2222, .little); // config timestamp
    try wr.writeInt(u16, @intCast(crtcs.len), .little);
    try wr.writeInt(u16, @intCast(outputs.len), .little);
    try wr.writeInt(u16, @intCast(modes.len), .little);
    try wr.writeInt(u16, 0, .little); // names length
    try wr.splatByteAll(0, 8);
    for (crtcs) |c| try wr.writeInt(u32, c, .little);
    for (outputs) |o| try wr.writeInt(u32, o, .little);
    for (modes) |m| try m.write(wr, 0);
    return w.toOwnedSlice();
}

/// A `GetCrtcInfo` reply.
fn crtcReply(status: u8, x: i16, y: i16, w: u16, h: u16, mode: u32) [40]u8 {
    var b: [40]u8 = @splat(0);
    b[0] = 1;
    b[1] = status;
    std.mem.writeInt(u32, b[4..8], 2, .little);
    std.mem.writeInt(i16, b[12..14], x, .little);
    std.mem.writeInt(i16, b[14..16], y, .little);
    std.mem.writeInt(u16, b[16..18], w, .little);
    std.mem.writeInt(u16, b[18..20], h, .little);
    std.mem.writeInt(u32, b[20..24], mode, .little);
    return b;
}

test "the CRTC ids and modes of a resources reply, and a short one" {
    const modes = [_]randr.ModeInfo{ mode_1024, .{ .id = 6, .dot_clock = 1 } };
    const r = try resourcesReply(&.{ 0x10, 0x11 }, &.{ 0x20, 0x21, 0x22 }, &modes);
    defer T.allocator.free(r);
    var ids: [randr.max_crtcs]u32 = undefined;
    try T.expectEqualSlices(u32, &.{ 0x10, 0x11 }, randr.crtcIds(r, &ids));
    try T.expectEqual(mode_1024, randr.findMode(r, 5).?);
    try T.expectEqual(@as(u32, 6), randr.findMode(r, 6).?.id);
    try T.expectEqual(@as(?randr.ModeInfo, null), randr.findMode(r, 7));
    // Cut off in the modes, in the ids, or before the header.
    try T.expectEqual(@as(?randr.ModeInfo, null), randr.findMode(r[0 .. r.len - 8], 6));
    try T.expectEqual(@as(usize, 1), randr.crtcIds(r[0..36], &ids).len);
    try T.expectEqual(@as(usize, 0), randr.crtcIds(r[0..20], &ids).len);
    try T.expectEqual(@as(?randr.ModeInfo, null), randr.findMode(r[0..20], 5));
}

test "more CRTCs than are read are cut off" {
    var crtcs: [20]u32 = undefined;
    for (&crtcs, 0..) |*c, i| c.* = @intCast(i + 1);
    const r = try resourcesReply(&crtcs, &.{}, &.{});
    defer T.allocator.free(r);
    var ids: [randr.max_crtcs]u32 = undefined;
    try T.expectEqual(@as(usize, randr.max_crtcs), randr.crtcIds(r, &ids).len);
}

test "the layout picks the CRTC under a point, the slowest of a mirrored pair, and nothing outside every CRTC" {
    var m60 = mode_1024;
    m60.id = 5;
    var m144 = mode_1024;
    m144.id = 6;
    m144.dot_clock = 150_000_000;
    const res = try resourcesReply(&.{ 1, 2, 3, 4, 5 }, &.{}, &.{ m60, m144 });
    defer T.allocator.free(res);

    var l: randr.Layout = .{};
    l.add(&crtcReply(0, 0, 0, 1024, 768, 5), res); // left, 60 Hz
    l.add(&crtcReply(0, 1024, 0, 800, 600, 6), res); // right, 144 Hz
    l.add(&crtcReply(0, 0, 0, 0, 0, 0), res); // off
    l.add(&crtcReply(1, 0, 0, 100, 100, 5), res); // a failed read
    l.add(crtcReply(0, 0, 0, 100, 100, 5)[0..20], res); // short
    l.add(&crtcReply(0, -500, -400, 500, 400, 99), res); // a mode the reply lacks: on, rate unknown
    try T.expectEqual(@as(usize, 3), l.len);
    try T.expectEqual(mode_1024.refreshNs(), l.refreshAt(512, 384));
    try T.expectEqual(m144.refreshNs(), l.refreshAt(1024, 0)); // its top-left pixel
    try T.expectEqual(m144.refreshNs(), l.refreshAt(1823, 599));
    try T.expectEqual(@as(u32, 0), l.refreshAt(1824, 599)); // one past
    try T.expectEqual(@as(u32, 0), l.refreshAt(1500, 600));
    try T.expectEqual(@as(u32, 0), l.refreshAt(-1, 0));
    try T.expectEqual(@as(u32, 0), l.refreshAt(-100, -100)); // on the one with no known rate

    // Mirrored: the longer interval wins, and an unknown one is passed over.
    var mirror: randr.Layout = .{};
    mirror.add(&crtcReply(0, 0, 0, 1024, 768, 6), res);
    mirror.add(&crtcReply(0, 0, 0, 1024, 768, 5), res);
    mirror.add(&crtcReply(0, 0, 0, 1024, 768, 99), res);
    try T.expectEqual(mode_1024.refreshNs(), mirror.refreshAt(10, 10));

    var full: randr.Layout = .{};
    for (0..randr.max_crtcs + 3) |_| full.add(&crtcReply(0, 0, 0, 10, 10, 5), res);
    try T.expectEqual(@as(usize, randr.max_crtcs), full.len);
}

// ---------------------------------------------------------------- a scripted server

/// A server that answers what `Randr` asks, with the displays it is given.
const Script = struct {
    fake: *x11_tests.Fake,
    setup: []const u8,
    /// Whether the server has the extension at all, and its version.
    present: bool = true,
    version: [2]u32 = .{ 1, 5 },
    modes: []const randr.ModeInfo = &.{},
    /// One per CRTC (ids 0x300, 0x301, ...): its reply, or null for one that is gone by the time it is asked about.
    crtcs: []const ?[40]u8 = &.{},
    selected: std.atomic.Value(u32) = .init(0),

    fn run(self: *Script) void {
        const rc = linux.accept(self.fake.fd, null, null);
        if (linux.errno(rc) != .SUCCESS) return;
        const c: i32 = @intCast(rc);
        defer _ = linux.close(c);
        var buf: [4096]u8 = undefined;
        _ = linux.read(c, &buf, buf.len); // the setup request
        _ = linux.write(c, self.setup.ptr, self.setup.len);
        var have: usize = 0;
        var seq: u16 = 0;
        while (true) {
            const n = linux.read(c, buf[have..].ptr, buf.len - have);
            if (linux.errno(n) != .SUCCESS or n == 0) return;
            have += n;
            var at: usize = 0;
            while (have - at >= 4) {
                const len = @as(usize, std.mem.readInt(u16, buf[at + 2 ..][0..2], .little)) * 4;
                if (len == 0 or have - at < len) break;
                seq +%= 1;
                self.answer(c, seq, buf[at..][0..len]);
                at += len;
            }
            std.mem.copyForwards(u8, buf[0 .. have - at], buf[at..have]);
            have -= at;
        }
    }

    fn send(c: i32, seq: u16, data: u8, body: []const u8) void {
        var head = [_]u8{ 1, data, 0, 0, 0, 0, 0, 0 };
        std.mem.writeInt(u16, head[2..4], seq, .little);
        _ = linux.write(c, &head, head.len);
        _ = linux.write(c, body.ptr, body.len);
    }

    fn answer(self: *Script, c: i32, seq: u16, req: []const u8) void {
        if (req[0] == 98) { // QueryExtension
            var r: [32]u8 = @splat(0);
            r[0] = 1;
            std.mem.writeInt(u16, r[2..4], seq, .little);
            r[8] = @intFromBool(self.present);
            r[9] = opcode;
            r[10] = 89;
            _ = linux.write(c, &r, r.len);
            return;
        }
        if (req[0] != opcode) return;
        switch (req[1]) {
            0 => {
                var b: [24]u8 = @splat(0);
                std.mem.writeInt(u32, b[0..4], self.version[0], .little);
                std.mem.writeInt(u32, b[4..8], self.version[1], .little);
                send(c, seq, 0, &b);
            },
            4 => _ = self.selected.fetchAdd(1, .acq_rel),
            25 => {
                const ids = [_]u32{ 0x300, 0x301, 0x302 };
                const r = resourcesReply(ids[0..self.crtcs.len], &.{}, self.modes) catch return;
                defer T.allocator.free(r);
                var head = r[0..8].*;
                std.mem.writeInt(u16, head[2..4], seq, .little);
                _ = linux.write(c, &head, head.len);
                _ = linux.write(c, r[8..].ptr, r.len - 8);
            },
            20 => {
                const id = std.mem.readInt(u32, req[4..8], .little);
                if (self.crtcs[id - 0x300]) |info| {
                    var b = info;
                    std.mem.writeInt(u16, b[2..4], seq, .little);
                    _ = linux.write(c, &b, b.len);
                } else {
                    var e: [32]u8 = @splat(0);
                    e[1] = 200;
                    std.mem.writeInt(u16, e[2..4], seq, .little);
                    std.mem.writeInt(u32, e[4..8], id, .little);
                    e[8] = 20;
                    e[10] = opcode;
                    _ = linux.write(c, &e, e.len);
                }
            },
            else => {},
        }
    }
};

/// Runs `init` against a script and returns what it made, with the connection closed behind it.
fn initAgainst(s: *Script) !?randr.Randr {
    const t = try std.Thread.spawn(.{}, Script.run, .{s});
    defer t.join();
    var opts = x11_tests.fakeOptions(s.fake);
    opts.timeout_ms = 5000;
    var conn = try x11.Conn.connect(T.allocator, opts);
    defer conn.deinit();
    return randr.Randr.init(&conn);
}

fn scriptSetup() ![]u8 {
    return x11_tests.setupReply(T.allocator, &.{.{ .root = 0x100, .root_visual = 0x20, .depth = 24, .width = 3000, .height = 1000, .depths = &.{1} }});
}

test "a server with two displays: init reads both, selects the events, and refresh follows a change" {
    var f = try x11_tests.Fake.start();
    defer f.stop();
    const setup = try scriptSetup();
    defer T.allocator.free(setup);
    var m144 = mode_1024;
    m144.id = 6;
    m144.dot_clock = 150_000_000;
    var s: Script = .{
        .fake = &f,
        .setup = setup,
        .modes = &.{ mode_1024, m144 },
        .crtcs = &.{ crtcReply(0, 0, 0, 1024, 768, 5), crtcReply(0, 1024, 0, 1920, 1080, 6), null },
    };
    const r = (try initAgainst(&s)).?;
    try T.expectEqual(@as(u32, 1), s.selected.load(.acquire));
    try T.expectEqual(opcode, r.opcode);
    try T.expectEqual(@as(usize, 2), r.layout.len); // the third was gone by the time it was asked about
    try T.expectEqual(mode_1024.refreshNs(), r.refreshAt(100, 100));
    try T.expectEqual(m144.refreshNs(), r.refreshAt(1500, 500));
    try T.expectEqual(@as(u32, 0), r.refreshAt(3000, 500));
    try T.expect(r.isChange(89));
    try T.expect(r.isChange(90));
    try T.expect(!r.isChange(88));
    try T.expect(!r.isChange(91));
}

test "two CRTCs gone by the time they are asked about are two fewer, each error its own request's, not a timeout" {
    var f = try x11_tests.Fake.start();
    defer f.stop();
    const setup = try scriptSetup();
    defer T.allocator.free(setup);
    var s: Script = .{ .fake = &f, .setup = setup, .modes = &.{mode_1024}, .crtcs = &.{ null, null, crtcReply(0, 0, 0, 1024, 768, 5) } };
    const r = (try initAgainst(&s)).?;
    try T.expectEqual(@as(usize, 1), r.layout.len);
    try T.expectEqual(mode_1024.refreshNs(), r.refreshAt(100, 100));
}

test "a server without RANDR, or with one older than 1.3, has no refresh and is not an error" {
    var f = try x11_tests.Fake.start();
    defer f.stop();
    const setup = try scriptSetup();
    defer T.allocator.free(setup);
    var none: Script = .{ .fake = &f, .setup = setup, .present = false };
    try T.expectEqual(@as(?randr.Randr, null), try initAgainst(&none));

    var old: Script = .{ .fake = &f, .setup = setup, .version = .{ 1, 2 } };
    try T.expectEqual(@as(?randr.Randr, null), try initAgainst(&old));
    try T.expectEqual(@as(u32, 0), old.selected.load(.acquire));
}

// ---------------------------------------------------------------- Xvfb

/// The root's CRTC and first output, and the resources' configuration timestamp.
const Ids = struct { crtc: u32, output: u32, config: u32 };

fn firstIds(conn: *x11.Conn, opc: u8) !Ids {
    const r = try conn.awaitReply(try conn.request(randr.req.getScreenResourcesCurrent, .{ opc, conn.setup.root }));
    defer r.deinit();
    const ncrtcs = r.u16At(16);
    try T.expect(ncrtcs >= 1 and r.u16At(18) >= 1);
    return .{ .crtc = r.u32At(32), .output = r.u32At(32 + @as(usize, ncrtcs) * 4), .config = r.u32At(12) };
}

/// Makes `mode` (named `name`) on the server's output and puts the CRTC on it. The mode lives as long as `conn` does.
fn useMode(conn: *x11.Conn, opc: u8, mode: randr.ModeInfo, name: []const u8) !void {
    const m = try conn.awaitReply(try conn.request(randr.req.createMode, .{ opc, conn.setup.root, mode, name }));
    const id = m.u32At(8);
    m.deinit();
    const i = try firstIds(conn, opc);
    _ = try conn.request(randr.req.addOutputMode, .{ opc, i.output, id });
    const c = try conn.awaitReply(try conn.request(randr.req.setCrtcConfig, .{ opc, i.crtc, i.config, @as(i16, 0), @as(i16, 0), id, &[_]u32{i.output} }));
    defer c.deinit();
    try T.expectEqual(@as(u8, 0), c.data()); // Success
}

fn pumpUntilRefresh(host: *win.HostWindow, child: *win.ChildWindow, want: u32) !void {
    for (0..300) |_| {
        if (child.metrics().refresh_ns == want) return;
        host.wait(20);
        _ = host.pump();
    }
    return error.TimedOut;
}

test "Xvfb's one display has a mode with no rate: the layout has it, and the refresh interval is unknown" {
    const rig = try xtest_rig.Rig.start(.{});
    defer rig.stop();
    const r = (try randr.Randr.init(&rig.poke)).?;
    try T.expectEqual(@as(usize, 1), r.layout.len);
    try T.expectEqual(randr.Monitor{ .x = 0, .y = 0, .width = 1024, .height = 768, .refresh_ns = 0 }, r.layout.items[0]);

    const host = try win.HostWindow.create(T.allocator, "t", 200, 100, true, .auto);
    defer host.destroy();
    const child = try win.ChildWindow.create(T.allocator, .{ .host = host }, .{});
    defer child.destroy();
    host.attach(child);
    try T.expectEqual(@as(u32, 0), child.metrics().refresh_ns);
    try T.expect(child.randr != null);
}

test "a window follows the display's mode, its change, and its own move off the display and back" {
    const rig = try xtest_rig.Rig.start(.{});
    defer rig.stop();
    const opc = (try rig.poke.queryExtension("RANDR")).?.major_opcode;
    var fast = mode_1024;
    fast.dot_clock = 150_000_000;
    try useMode(&rig.poke, opc, mode_1024, "wgz60");

    const host = try win.HostWindow.create(T.allocator, "t", 200, 100, true, .auto);
    defer host.destroy();
    const child = try win.ChildWindow.create(T.allocator, .{ .host = host }, .{});
    defer child.destroy();
    var seen: Seen = .{};
    child.setMetricsHook(Seen.onMetrics, &seen);
    host.attach(child);
    try T.expectEqual(mode_1024.refreshNs(), child.metrics().refresh_ns);
    try T.expectEqual(@as(u32, 200), child.metrics().width);
    var evs: [16]input.InputEvent = undefined;
    _ = child.input.drain(&evs);
    seen = .{};

    // The server's mode changes: RRScreenChangeNotify and RRNotify, and a metrics event with the new interval.
    try useMode(&rig.poke, opc, fast, "wgz144");
    try pumpUntilRefresh(host, child, fast.refreshNs());
    try T.expect(seen.calls >= 1);
    try T.expectEqual(fast.refreshNs(), seen.last.refresh_ns);
    try T.expectEqual(@as(u32, 200), seen.last.width);
    var got = false;
    for (evs[0..child.input.drain(&evs)]) |e| got = got or (e == .metrics and e.metrics.refresh_ns == fast.refreshNs());
    try T.expect(got);

    // Moved so that its centre is off every display, it has none; moved back, it has one again.
    try rig.poke.configureWindow(host.window, .{ .x = 5000 });
    try rig.poke.sync();
    try pumpUntilRefresh(host, child, 0);
    try T.expectEqual(@as(u32, 200), child.metrics().width);
    try rig.poke.configureWindow(host.window, .{ .x = 100, .y = 100 });
    try rig.poke.sync();
    try pumpUntilRefresh(host, child, fast.refreshNs());

    // Hidden, it keeps the interval; moved while hidden, it has the new one when it is shown.
    try rig.poke.unmapWindow(host.window);
    try rig.poke.sync();
    for (0..200) |_| {
        if (child.metrics().width == 0) break;
        host.wait(20);
        _ = host.pump();
    }
    try T.expectEqual(@as(u32, 0), child.metrics().width);
    try T.expectEqual(fast.refreshNs(), child.metrics().refresh_ns);
    try rig.poke.configureWindow(host.window, .{ .x = 5000 });
    try rig.poke.mapWindow(host.window);
    try rig.poke.sync();
    try pumpUntilRefresh(host, child, 0);
    for (0..200) |_| {
        if (child.metrics().width != 0) break;
        host.wait(20);
        _ = host.pump();
    }
    try T.expectEqual(@as(u32, 200), child.metrics().width);
}

test "a child of a foreign window follows the display under it" {
    const rig = try xtest_rig.Rig.start(.{});
    defer rig.stop();
    const opc = (try rig.poke.queryExtension("RANDR")).?.major_opcode;
    try useMode(&rig.poke, opc, mode_1024, "wgz60");
    const parent = try rig.poke.allocId();
    try rig.poke.createWindow(.{ .id = parent, .parent = rig.poke.setup.root, .x = 3000, .y = 0, .width = 200, .height = 100 });
    try rig.poke.mapWindow(parent);
    try rig.poke.sync();
    const child = try win.ChildWindow.create(T.allocator, .{ .x11 = .{ .display = rig.srv.display(), .window = parent } }, .{ .width = 200, .height = 100 });
    defer child.destroy();
    try T.expectEqual(@as(u32, 0), child.metrics().refresh_ns); // off every display

    try rig.poke.configureWindow(parent, .{ .x = 10 });
    try rig.poke.sync();
    var pfd = [_]linux.pollfd{.{ .fd = child.fd(), .events = linux.POLL.IN }};
    child.setBounds(1, 0, 200, 100); // what a host does when its layout moves the child
    while (child.metrics().refresh_ns == 0) {
        try T.expect(linux.poll(&pfd, 1, 5000) == 1);
        try T.expect(child.pump());
    }
    try T.expectEqual(mode_1024.refreshNs(), child.metrics().refresh_ns);
}

const Seen = struct {
    calls: usize = 0,
    last: input.Metrics = .{ .width = 0, .height = 0 },

    fn onMetrics(ctx: ?*anyopaque, m: input.Metrics) void {
        const self: *Seen = @ptrCast(@alignCast(ctx.?));
        self.calls += 1;
        self.last = m;
    }
};
