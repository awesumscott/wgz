//! Tests of the D-Bus client and of the IME logic (`dbus.zig`, `ime.zig`) against the fake daemon (`testing.ime`, which is `ime_fake.zig`), without a window.
const std = @import("std");
const input = @import("wgz_input");
const dbus = @import("dbus.zig");
const ime = @import("ime.zig");
const fake = @import("testing.zig").ime;
const xvfb = @import("xvfb.zig");
const linux = std.os.linux;
const T = std.testing;

const Env = fake.Env;

/// Sleeps `ms` milliseconds.
pub fn sleepMs(ms: u32) void {
    _ = linux.poll(undefined, 0, @intCast(ms));
}

// ---------------------------------------------------------------- marshalling

test "dbus: values round trip through the builder and the reader, with their alignment" {
    var buf: [256]u8 = undefined;
    var b: dbus.Builder = .{ .buf = &buf };
    try b.byte(7);
    try b.u32_(0xdeadbeef);
    try b.byte(1);
    try b.u64_(0x0102030405060708);
    try b.i32_(-5);
    try b.boolean(true);
    try b.string("héllo");
    try b.signature("a{sv}");
    const arr = try b.beginArray(8);
    try b.pad(8);
    try b.string("k");
    try b.signature("u");
    try b.u32_(9);
    b.endArray(arr);
    const empty = try b.beginArray(8);
    b.endArray(empty);
    try b.byte(0xAA);

    var r: dbus.Reader = .{ .data = b.buf[0..b.len] };
    try T.expectEqual(@as(u8, 7), try r.byte());
    try T.expectEqual(@as(u32, 0xdeadbeef), try r.u32_());
    try T.expectEqual(@as(u8, 1), try r.byte());
    try r.pad(8);
    try T.expectEqual(@as(usize, 16), r.pos); // the u64 sits on an 8 boundary
    r.pos += 8;
    try T.expectEqual(@as(i32, -5), try r.i32_());
    try T.expect(try r.boolean());
    try T.expectEqualStrings("héllo", try r.string());
    try T.expectEqualStrings("a{sv}", try r.signature());
    const n = try r.beginArray(8);
    const start = r.pos;
    try r.pad(8);
    try T.expectEqualStrings("k", try r.string());
    try T.expectEqualStrings("u", try r.signature());
    try T.expectEqual(@as(u32, 9), try r.u32_());
    try T.expectEqual(n, r.pos - start);
    try T.expectEqual(@as(usize, 0), try r.beginArray(8));
    try T.expectEqual(@as(u8, 0xAA), try r.byte());
    try T.expectError(error.ProtocolError, r.byte());
}

test "dbus: skip walks the types the daemons use, and rejects the rest" {
    var buf: [512]u8 = undefined;
    var b: dbus.Builder = .{ .buf = &buf };
    // An IBusText in a variant (ibus's commit), then a u after it.
    try b.signature("(sa{sv}sv)");
    try b.pad(8);
    try b.string("IBusText");
    const a = try b.beginArray(8);
    try b.pad(8);
    try b.string("key");
    try b.signature("y");
    try b.byte(3);
    b.endArray(a);
    try b.string("text");
    try b.signature("(sa{sv}av)");
    try b.pad(8);
    try b.string("IBusAttrList");
    const e = try b.beginArray(8);
    b.endArray(e);
    const av = try b.beginArray(1);
    b.endArray(av);
    try b.u32_(42);
    var r: dbus.Reader = .{ .data = b.buf[0..b.len] };
    try T.expectEqual(@as(usize, 1), try r.skip("v"));
    try T.expectEqual(@as(u32, 42), try r.u32_());

    // The fixed-size and string types, over zeros.
    const zeros: [40]u8 = @splat(0);
    for ([_][]const u8{ "y", "n", "q", "b", "i", "u", "h", "x", "t", "d", "(ii)", "{yy}", "ai" }) |sig| {
        var z: dbus.Reader = .{ .data = &zeros };
        try T.expectEqual(sig.len, try z.skip(sig));
    }
    var s: dbus.Reader = .{ .data = &.{ 0, 0, 0, 0, 0 } };
    try T.expectEqual(@as(usize, 1), try s.skip("o"));
    var g: dbus.Reader = .{ .data = &.{ 0, 0 } };
    try T.expectEqual(@as(usize, 1), try g.skip("g"));

    var z: dbus.Reader = .{ .data = &zeros };
    try T.expectError(error.ProtocolError, z.skip(""));
    try T.expectError(error.ProtocolError, z.skip("?"));
    var short: dbus.Reader = .{ .data = &.{ 1, 0 } };
    try T.expectError(error.ProtocolError, short.skip("u"));
    var unterminated: dbus.Reader = .{ .data = &zeros };
    try T.expectError(error.ProtocolError, unterminated.skip("(ii"));
    // A variant whose signature is not one complete type.
    var bad: dbus.Reader = .{ .data = &.{ 2, 'u', 'u', 0, 0, 0, 0, 0, 0, 0, 0, 0 } };
    try T.expectError(error.ProtocolError, bad.skip("v"));
}

test "dbus: complete type lengths" {
    try T.expectEqual(@as(usize, 5), try dbus.typeLen("a{sv}"));
    try T.expectEqual(@as(usize, 4), try dbus.typeLen("(ii)u"));
    try T.expectEqual(@as(usize, 1), try dbus.typeLen("uu"));
    try T.expectEqual(@as(usize, 2), try dbus.typeLen("ai"));
    try T.expectError(error.ProtocolError, dbus.typeLen("(i"));
    try T.expectError(error.ProtocolError, dbus.typeLen(""));
    try T.expectError(error.ProtocolError, dbus.typeLen("a"));
}

test "dbus: a message with every header field encodes, frames and parses back" {
    var buf: [512]u8 = undefined;
    var o: dbus.Builder = .{ .buf = &buf };
    var body_buf: [32]u8 = undefined;
    var body: dbus.Builder = .{ .buf = &body_buf };
    try body.u32_(5);
    try body.string("x");
    try dbus.encode(&o, .{
        .kind = .signal,
        .flags = 1,
        .serial = 77,
        .path = "/a/b",
        .interface = "a.B",
        .member = "Go",
        .error_name = "a.B.Err",
        .reply_serial = 12,
        .destination = "a.dest",
        .sender = ":1.9",
        .signature = "us",
    }, body.buf[0..body.len]);
    const bytes = o.buf[0..o.len];
    try T.expectEqual(bytes.len, (try dbus.frameLen(bytes)).?);
    try T.expectEqual(@as(?usize, null), try dbus.frameLen(bytes[0..15]));
    const m = try dbus.parse(bytes);
    const h = m.header;
    try T.expect(h.kind == .signal and h.flags == 1 and h.serial == 77 and h.reply_serial.? == 12);
    try T.expectEqualStrings("/a/b", h.path.?);
    try T.expectEqualStrings("a.B", h.interface.?);
    try T.expectEqualStrings("Go", h.member.?);
    try T.expectEqualStrings("a.B.Err", h.error_name.?);
    try T.expectEqualStrings("a.dest", h.destination.?);
    try T.expectEqualStrings(":1.9", h.sender.?);
    try T.expectEqualStrings("us", h.signature);
    try T.expect(m.isSignal("a.B", "Go") and !m.isSignal("a.B", "No") and !m.isSignal("x.Y", "Go"));
    var r = m.reader();
    try T.expectEqual(@as(u32, 5), try r.u32_());
    try T.expectEqualStrings("x", try r.string());
}

test "dbus: malformed messages are protocol errors, and a message that cannot fit is too large" {
    var buf: [128]u8 = undefined;
    var o: dbus.Builder = .{ .buf = &buf };
    try dbus.encode(&o, .{ .kind = .method_call, .serial = 1, .path = "/", .member = "M" }, "");
    var bytes: [128]u8 = undefined;
    @memcpy(bytes[0..o.len], o.buf[0..o.len]);
    const good = bytes[0..o.len];
    _ = try dbus.parse(good);

    bytes[0] = 'B'; // big endian
    try T.expectError(error.ProtocolError, dbus.frameLen(good));
    bytes[0] = 'l';
    bytes[1] = 9; // no such kind
    try T.expectError(error.ProtocolError, dbus.parse(good));
    bytes[1] = 1;
    try T.expectError(error.ProtocolError, dbus.parse(good[0 .. good.len - 1])); // not the whole message
    std.mem.writeInt(u32, bytes[4..8], dbus.max_message, .little);
    try T.expectError(error.TooLarge, dbus.frameLen(good));
    std.mem.writeInt(u32, bytes[4..8], 0, .little);
    std.mem.writeInt(u32, bytes[12..16], 5, .little); // fields cut short by the length
    try T.expectError(error.ProtocolError, dbus.parse(good));

    var tiny: [8]u8 = undefined;
    var small: dbus.Builder = .{ .buf = &tiny };
    try T.expectError(error.TooLarge, dbus.encode(&small, .{ .kind = .method_call, .path = "/" }, ""));
    try T.expectError(error.TooLarge, small.string("far too long for eight bytes"));

    // A header field this client does not know is skipped, and the ones after it are still read.
    var raw_buf: [64]u8 = undefined;
    var raw: dbus.Builder = .{ .buf = &raw_buf };
    try raw.raw(&.{ 'l', 1, 0, 1 });
    try raw.u32_(0);
    try raw.u32_(1);
    const fields = try raw.beginArray(8);
    try raw.pad(8);
    try raw.byte(99);
    try raw.signature("u");
    try raw.u32_(5);
    try raw.pad(8);
    try raw.byte(3);
    try raw.signature("s");
    try raw.string("Member");
    raw.endArray(fields);
    try raw.pad(8);
    const m = try dbus.parse(raw.buf[0..raw.len]);
    try T.expectEqualStrings("Member", m.header.member.?);
}

test "dbus: addresses give the first path or abstract socket, unescaped" {
    var buf: [108]u8 = undefined;
    try T.expectEqualStrings("/run/user/1000/bus", (try dbus.parseAddress("unix:path=/run/user/1000/bus", &buf)).unix);
    try T.expectEqualStrings("/tmp/dbus-X,guid", (try dbus.parseAddress("unix:guid=ab,path=/tmp/dbus-X%2cguid", &buf)).unix);
    try T.expectEqualStrings("/tmp/dbus-ab", (try dbus.parseAddress("tcp:host=h,port=1;unix:abstract=/tmp/dbus-ab,guid=1", &buf)).abstract);
    try T.expectError(error.BadAddress, dbus.parseAddress("tcp:host=localhost,port=1", &buf));
    try T.expectError(error.BadAddress, dbus.parseAddress("unix:runtime=yes", &buf));
    try T.expectError(error.BadAddress, dbus.parseAddress("unix:path=/a%2", &buf));
    try T.expectError(error.BadAddress, dbus.parseAddress("unix:path=/a%zz", &buf));
    var long: [130]u8 = @splat('x');
    @memcpy(long[0..10], "unix:path=");
    try T.expectError(error.BadAddress, dbus.parseAddress(&long, &buf));
    try T.expectError(error.BadAddress, dbus.parseAddress("", &buf));
    try T.expectError(error.BadAddress, dbus.parseAddress("garbage", &buf));
}

// ---------------------------------------------------------------- connecting

test "dbus: EXTERNAL auth sends this user's id in hex, and Hello is answered" {
    const f = try fake.Fake.start(T.allocator, .{});
    defer f.stop();
    var abuf: [128]u8 = undefined;
    var c = try dbus.Conn.open(T.allocator, f.address(&abuf), 1000);
    defer c.deinit();
    var want: [64]u8 = undefined;
    const uid = try std.fmt.bufPrint(&want, "{d}", .{linux.getuid()});
    var hex: [64]u8 = undefined;
    const h = try std.fmt.bufPrint(&hex, "{x}", .{uid});
    try T.expectEqualStrings(h, f.auth_hex[0..f.auth_len]);
}

test "dbus: a refused auth, a silent peer and a missing socket are errors, not hangs" {
    {
        const f = try fake.Fake.start(T.allocator, .{ .reject_auth = true });
        defer f.stop();
        var abuf: [128]u8 = undefined;
        try T.expectError(error.AuthFailed, dbus.Conn.open(T.allocator, f.address(&abuf), 1000));
    }
    {
        const f = try fake.Fake.start(T.allocator, .{ .silent = true });
        defer f.stop();
        var abuf: [128]u8 = undefined;
        try T.expectError(error.Timeout, dbus.Conn.open(T.allocator, f.address(&abuf), 100));
    }
    try T.expectError(error.ConnectFailed, dbus.Conn.open(T.allocator, "unix:abstract=wgz-no-such-bus", 100));
    try T.expectError(error.BadAddress, dbus.Conn.open(T.allocator, "tcp:host=x", 100));
}

test "dbus: a call the peer does not know is answered with an error message" {
    const f = try fake.Fake.start(T.allocator, .{});
    defer f.stop();
    var abuf: [128]u8 = undefined;
    var c = try dbus.Conn.open(T.allocator, f.address(&abuf), 1000);
    defer c.deinit();
    const m = try c.call(.{ .kind = .method_call, .destination = "x.y", .path = "/", .member = "Nope" }, "", dbus.nowMs() + 1000);
    try T.expect(m.header.kind == .err);
    try T.expectEqualStrings("org.freedesktop.DBus.Error.UnknownMethod", m.header.error_name.?);
}

test "dbus: a socket that fills up is a timeout, and one whose peer is gone is a closed connection" {
    var sv: [2]i32 = undefined;
    try T.expectEqual(linux.E.SUCCESS, linux.errno(linux.socketpair(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.CLOEXEC, 0, &sv)));
    var rx: [64]u8 = undefined;
    var c: dbus.Conn = .{ .alloc = T.allocator, .fd = sv[0], .rx = &rx };
    const big = try T.allocator.alloc(u8, 4 * 1024 * 1024); // more than a socket buffer holds
    defer T.allocator.free(big);
    @memset(big, 0);
    try T.expectError(error.Timeout, c.sendAll(big, dbus.nowMs() + 30));
    _ = linux.close(sv[1]);
    try T.expectError(error.ConnectionClosed, c.sendAll(big, dbus.nowMs() + 1000));
    _ = linux.close(sv[0]);
    // A descriptor that is not a socket.
    try T.expectError(error.ConnectionClosed, c.readAvailable());
    // A buffer that holds part of a message it has no room to finish: that message is too large.
    var full: dbus.Conn = .{ .alloc = T.allocator, .fd = -1, .rx = &rx, .rx_len = rx.len };
    @memcpy(rx[0..16], &[_]u8{ 'l', 4, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 64, 0, 0, 0 });
    try full.readAvailable();
    try T.expectError(error.TooLarge, full.next());
}

test "dbus: more messages waiting than the buffer holds are read as it empties, none lost and none too large" {
    var sv: [2]i32 = undefined;
    try T.expectEqual(linux.E.SUCCESS, linux.errno(linux.socketpair(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.CLOEXEC, 0, &sv)));
    defer _ = linux.close(sv[1]);
    var rx: [100]u8 = undefined;
    var c: dbus.Conn = .{ .alloc = T.allocator, .fd = sv[0], .rx = &rx };
    defer _ = linux.close(sv[0]);
    // Ten signals of more than half the buffer each.
    var wire: [1024]u8 = undefined;
    var len: usize = 0;
    for (0..10) |i| {
        var buf: [64]u8 = undefined;
        var b: dbus.Builder = .{ .buf = &buf };
        try dbus.encode(&b, .{ .kind = .signal, .serial = @intCast(i + 1), .path = "/p", .interface = "a.b", .member = "S" }, "");
        try T.expect(b.len > rx.len / 2 and b.len <= rx.len);
        @memcpy(wire[len..][0..b.len], b.buf[0..b.len]);
        len += b.len;
    }
    try T.expectEqual(@as(isize, @intCast(len)), @as(isize, @bitCast(linux.write(sv[1], &wire, len))));
    var got: u32 = 0;
    var rounds: usize = 0;
    while (got < 10 and rounds < 50) : (rounds += 1) {
        try c.readAvailable();
        while (try c.next()) |m| {
            got += 1;
            try T.expectEqual(got, m.header.serial);
        }
    }
    try T.expectEqual(@as(u32, 10), got);
}

test "dbus: a peer that hangs up ends the connection" {
    const f = try fake.Fake.start(T.allocator, .{});
    var abuf: [128]u8 = undefined;
    var c = try dbus.Conn.open(T.allocator, f.address(&abuf), 1000);
    defer c.deinit();
    f.stop(); // closes the connection
    var n: usize = 0;
    while (n < 300) : (n += 1) {
        sleepMs(5);
        c.readAvailable() catch |e| {
            try T.expectEqual(error.ConnectionClosed, e);
            return;
        };
    }
    return error.NotClosed;
}

// ---------------------------------------------------------------- the daemons' addresses

test "ime: ibus's address file is named by machine, host and display, and holds IBUS_ADDRESS" {
    var buf: [128]u8 = undefined;
    try T.expectEqualStrings("abc-unix-0", ime.ibusFileName(&buf, "abc", ":0").?);
    try T.expectEqualStrings("abc-unix-7", ime.ibusFileName(&buf, "abc", ":7.1").?);
    try T.expectEqualStrings("abc-host-3", ime.ibusFileName(&buf, "abc", "host:3.0").?);
    try T.expectEqual(@as(?[]const u8, null), ime.ibusFileName(&buf, "abc", "nodisplay"));
    try T.expectEqual(@as(?[]const u8, null), ime.ibusFileName(buf[0..4], "abc", ":0"));
    try T.expectEqualStrings("unix:path=/x,guid=1", ime.ibusAddressIn("# c\nIBUS_ADDRESS=unix:path=/x,guid=1\r\nIBUS_DAEMON_PID=5\n").?);
    try T.expectEqual(@as(?[]const u8, null), ime.ibusAddressIn("IBUS_DAEMON_PID=5\n"));
}

test "ime: ibus is found by IBUS_ADDRESS, else by the file under the config directory" {
    var tmp = T.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(T.io, "ibus/bus");
    try tmp.dir.writeFile(T.io, .{ .sub_path = "ibus/bus/mid-unix-5", .data = "IBUS_ADDRESS=unix:path=/from/file\n" });
    var cfg_buf: [128]u8 = undefined;
    const cfg = try std.fmt.bufPrint(&cfg_buf, ".zig-cache/tmp/{s}", .{tmp.sub_path});

    const direct = (try ime.findIbus(T.allocator, .{ .ibus = "unix:path=/direct" })).?;
    defer T.allocator.free(direct);
    try T.expectEqualStrings("unix:path=/direct", direct);

    const by_xdg = (try ime.findIbus(T.allocator, .{ .xdg_config = cfg, .display = ":5", .machine_id = "mid" })).?;
    defer T.allocator.free(by_xdg);
    try T.expectEqualStrings("unix:path=/from/file", by_xdg);

    // Through HOME/.config, with the machine id read from the system.
    const x11 = @import("x11.zig");
    const id = (x11.readFile(T.allocator, "/etc/machine-id") catch null) orelse (x11.readFile(T.allocator, "/var/lib/dbus/machine-id") catch null);
    if (id) |raw| {
        defer T.allocator.free(raw);
        try tmp.dir.createDirPath(T.io, ".config/ibus/bus");
        var name_buf: [128]u8 = undefined;
        const name = try std.fmt.bufPrint(&name_buf, ".config/ibus/bus/{s}-unix-6", .{std.mem.trim(u8, raw, " \r\n\t")});
        try tmp.dir.writeFile(T.io, .{ .sub_path = name, .data = "IBUS_ADDRESS=unix:path=/via/home\n" });
        const by_home = (try ime.findIbus(T.allocator, .{ .home = cfg, .display = ":6" })).?;
        defer T.allocator.free(by_home);
        try T.expectEqualStrings("unix:path=/via/home", by_home);
    }

    try T.expectEqual(@as(?[]u8, null), try ime.findIbus(T.allocator, .{ .xdg_config = cfg, .display = ":9", .machine_id = "mid" })); // no file
    try T.expectEqual(@as(?[]u8, null), try ime.findIbus(T.allocator, .{ .xdg_config = cfg, .machine_id = "mid" })); // no display
    try T.expectEqual(@as(?[]u8, null), try ime.findIbus(T.allocator, .{ .display = ":5", .machine_id = "mid" })); // no directory
    try T.expectEqual(@as(?[]u8, null), try ime.findIbus(T.allocator, .{ .xdg_config = &@as([600]u8, @splat('x')), .display = ":5", .machine_id = "mid" })); // path too long
}

test "ime: the machine id comes from the first file that can be read, and ibus is not found without one" {
    var tmp = T.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(T.io, "ibus/bus");
    try tmp.dir.writeFile(T.io, .{ .sub_path = "ibus/bus/fileid-unix-5", .data = "IBUS_ADDRESS=unix:path=/by/file\n" });
    try tmp.dir.writeFile(T.io, .{ .sub_path = "machine-id", .data = "fileid\n" });
    var cfg_buf: [128]u8 = undefined;
    const cfg = try std.fmt.bufPrint(&cfg_buf, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    var id_buf: [160]u8 = undefined;
    const id_file = try std.fmt.bufPrint(&id_buf, "{s}/machine-id", .{cfg});

    const found = (try ime.findIbus(T.allocator, .{ .xdg_config = cfg, .display = ":5", .machine_id_files = &.{ "no/such/machine-id", id_file } })).?;
    defer T.allocator.free(found);
    try T.expectEqualStrings("unix:path=/by/file", found);
    try T.expectEqual(@as(?[]u8, null), try ime.findIbus(T.allocator, .{ .xdg_config = cfg, .display = ":5", .machine_id_files = &.{ "no/such/machine-id", "none/either" } }));
}

// ---------------------------------------------------------------- the IME state

const Ev = union(enum) {
    text: u21,
    preedit: input.Preedit,
    key_text: struct { keycode: u8, state: u16 },
};

/// The window's part, recording what the IME hands it in order.
const Ctx = struct {
    ev: std.ArrayList(Ev) = .empty,
    origin: ?[2]i32 = .{ 0, 0 },

    fn deinit(self: *Ctx) void {
        self.ev.deinit(T.allocator);
    }

    pub fn imeText(self: *Ctx, cp: u21) void {
        self.ev.append(T.allocator, .{ .text = cp }) catch {};
    }

    pub fn imePreedit(self: *Ctx, p: input.Preedit) void {
        self.ev.append(T.allocator, .{ .preedit = p }) catch {};
    }

    pub fn imeKeyText(self: *Ctx, keycode: u8, state: u16) void {
        self.ev.append(T.allocator, .{ .key_text = .{ .keycode = keycode, .state = state } }) catch {};
    }

    pub fn imeOrigin(self: *Ctx) ?[2]i32 {
        return self.origin;
    }
};

/// Services the IME until `ctx` holds `n` events (3 s at most).
fn pumpUntil(im: *ime.Ime, ctx: *Ctx, n: usize) !void {
    const end = dbus.nowMs() + 3000;
    while (ctx.ev.items.len < n) {
        if (dbus.nowMs() > end) return error.Timeout;
        im.service(ctx);
        sleepMs(2);
    }
}

/// Waits (3 s at most) until the fake has `n` records of kind `tag`.
pub fn waitCount(f: *fake.Fake, comptime tag: std.meta.Tag(fake.Record), n: usize) !void {
    const end = dbus.nowMs() + 3000;
    while (f.count(tag) < n) {
        if (dbus.nowMs() > end) return error.Timeout;
        sleepMs(2);
    }
}

test "ime: Env.isolate that runs out of memory partway frees what it saved and changes nothing" {
    var outer = try Env.isolate(T.allocator);
    defer outer.restore();
    xvfb.setEnv("DBUS_SESSION_BUS_ADDRESS", "unix:abstract=wgz-oom");
    xvfb.setEnv("IBUS_ADDRESS", "unix:abstract=wgz-oom-ibus");
    xvfb.setEnv("XDG_CONFIG_HOME", "/nonexistent/wgz-oom");
    // The first copy succeeds and the second fails, so the errdefer has one saved value to free; T.allocator reports a leak.
    var failing: std.testing.FailingAllocator = .init(T.allocator, .{ .fail_index = 1 });
    try T.expectError(error.OutOfMemory, Env.isolate(failing.allocator()));
    try T.expectEqualStrings("unix:abstract=wgz-oom", std.mem.span(std.c.getenv("DBUS_SESSION_BUS_ADDRESS").?));
}

const want_focus: ime.Want = .{ .focus = true, .caret_gen = 1, .caret = .{ .x = 10, .y = 20, .width = 2, .height = 18 } };

fn startFake(env: *Env, flavor: ime.Flavor) !*fake.Fake {
    const f = try fake.Fake.start(T.allocator, .{ .flavor = flavor });
    env.use(f);
    return f;
}

test "ime: a handled key commits its text, an unhandled key types through the keymap, in key order whatever the delays" {
    for ([_]ime.Flavor{ .fcitx, .ibus }) |flavor| {
        var env = try Env.isolate(T.allocator);
        defer env.restore();
        const f = try startFake(&env, flavor);
        defer f.stop();
        try f.answer(&.{
            .{ .handled = true, .commit = "日本語\u{20BB7}" },
            .{ .delay_ms = 80 },
            .{},
            .{ .handled = true },
        });
        var im: ime.Ime = .{ .alloc = T.allocator };
        defer im.deinit();
        var ctx: Ctx = .{ .origin = .{ 100, 50 } };
        defer ctx.deinit();

        im.sync(&ctx, want_focus);
        try waitCount(f, .focus_in, 1);
        try waitCount(f, .cursor, 1);
        try T.expectEqual(@as(usize, 1), f.count(.create));
        try T.expectEqual(@as(u64, if (flavor == .fcitx) 0 else 8), f.last(.caps).?);
        try T.expectEqual([4]i32{ 110, 70, 2, 18 }, f.last(.cursor).?); // the caret in root coordinates

        for ([_]u8{ 38, 39, 40, 41 }) |kc| try T.expect(im.offerKey(&ctx, 'a', kc, 0x11, true, @as(u32, 1000) + kc));
        try T.expect(im.offerKey(&ctx, 'a', 41, 0x11, false, 2000));
        try pumpUntil(&im, &ctx, 6);
        try T.expectEqual(@as(usize, 6), ctx.ev.items.len);
        const want = [_]u21{ 0x65E5, 0x672C, 0x8A9E, 0x20BB7 };
        for (want, 0..) |cp, i| try T.expectEqual(cp, ctx.ev.items[i].text);
        try T.expectEqual(@as(u8, 39), ctx.ev.items[4].key_text.keycode); // the delayed key's text comes before the next key's
        try T.expectEqual(@as(u16, 0x11), ctx.ev.items[4].key_text.state);
        try T.expectEqual(@as(u8, 40), ctx.ev.items[5].key_text.keycode);

        try waitCount(f, .key, 5);
        const keys = try f.keys(T.allocator);
        defer T.allocator.free(keys);
        try T.expectEqual(@as(usize, 5), keys.len);
        try T.expectEqual(@as(u32, if (flavor == .fcitx) 38 else 30), keys[0].keycode); // ibus takes the evdev code
        try T.expectEqual(@as(u32, 'a'), keys[0].keyval);
        try T.expectEqual(@as(u32, 0x11), keys[0].state);
        try T.expect(!keys[0].release and keys[4].release);
    }
}

test "ime: the caret goes again when it moves, or the window does, and focus out and in go with the focus" {
    for ([_]ime.Flavor{ .fcitx, .ibus }) |flavor| {
        var env = try Env.isolate(T.allocator);
        defer env.restore();
        const f = try startFake(&env, flavor);
        defer f.stop();
        var im: ime.Ime = .{ .alloc = T.allocator };
        defer im.deinit();
        var ctx: Ctx = .{ .origin = .{ 100, 50 } };
        defer ctx.deinit();

        im.sync(&ctx, .{ .focus = false, .caret_gen = 0, .caret = .{} });
        try T.expectEqual(@as(usize, 0), f.count(.create)); // nothing to say until the window has focus and text is on
        try T.expectEqual(@as(?[4]i32, null), f.last(.cursor));
        im.sync(&ctx, want_focus);
        try waitCount(f, .cursor, 1);
        im.sync(&ctx, want_focus);
        im.sync(&ctx, want_focus);
        var moved = want_focus;
        moved.caret_gen = 2;
        moved.caret.x = 30.4;
        im.sync(&ctx, moved);
        try waitCount(f, .cursor, 2);
        try T.expectEqual([4]i32{ 130, 70, 2, 18 }, f.last(.cursor).?);
        // The same caret after the window moved: the new place is sent.
        ctx.origin = .{ 200, 60 };
        im.moved();
        im.sync(&ctx, moved);
        try waitCount(f, .cursor, 3);
        try T.expectEqual([4]i32{ 230, 80, 2, 18 }, f.last(.cursor).?);
        // A window that did not move says nothing.
        im.moved();
        im.sync(&ctx, moved);
        // An origin that cannot be had sends nothing, and is asked again.
        ctx.origin = null;
        moved.caret_gen = 3;
        im.sync(&ctx, moved);
        ctx.origin = .{ 200, 60 };
        im.sync(&ctx, moved);

        im.sync(&ctx, .{ .focus = false, .caret_gen = 3, .caret = moved.caret });
        try waitCount(f, .focus_out, 1);
        im.sync(&ctx, .{ .focus = false, .caret_gen = 3, .caret = moved.caret });
        im.sync(&ctx, moved);
        try waitCount(f, .focus_in, 2);
        try waitCount(f, .cursor, 4); // the daemon forgets the caret with the focus, so it is told again
        try T.expectEqual(@as(usize, 4), f.count(.cursor));
        try T.expectEqual(@as(usize, 1), f.count(.focus_out));
        try T.expectEqual(@as(usize, 1), f.count(.create)); // one context for the window's life
    }
}

test "ime: a daemon that does not answer is dropped after the timeout, its keys type through the keymap, and typing goes on" {
    var env = try Env.isolate(T.allocator);
    defer env.restore();
    const f = try startFake(&env, .fcitx);
    defer f.stop();
    f.setDefault(.{ .hang = true });
    var im: ime.Ime = .{ .alloc = T.allocator };
    defer im.deinit();
    var ctx: Ctx = .{};
    defer ctx.deinit();
    im.sync(&ctx, want_focus);
    try T.expect(im.fd() >= 0);
    try T.expectEqual(@as(?u32, null), im.timeoutMs());
    const t0 = dbus.nowMs();
    try T.expect(im.offerKey(&ctx, 'a', 38, 0, true, 1));
    try T.expect(im.offerKey(&ctx, 'b', 39, 0, true, 2));
    try T.expect(im.timeoutMs().? <= ime.timeout_ms);
    try pumpUntil(&im, &ctx, 2);
    try T.expect(dbus.nowMs() - t0 >= ime.timeout_ms - 100);
    try T.expectEqual(@as(u8, 38), ctx.ev.items[0].key_text.keycode);
    try T.expectEqual(@as(u8, 39), ctx.ev.items[1].key_text.keycode);
    try T.expect(!im.offerKey(&ctx, 'c', 40, 0, true, 3)); // the keymap path alone from now on
    try T.expectEqual(@as(i32, -1), im.fd());
    im.sync(&ctx, want_focus); // and no new attempt for a while
    try T.expectEqual(@as(u32, 1), f.connections);
}

test "ime: more unanswered keys than the queue holds drop the daemon, and no key is lost or reordered" {
    var env = try Env.isolate(T.allocator);
    defer env.restore();
    const f = try startFake(&env, .ibus);
    defer f.stop();
    f.setDefault(.{ .hang = true });
    var im: ime.Ime = .{ .alloc = T.allocator };
    defer im.deinit();
    var ctx: Ctx = .{};
    defer ctx.deinit();
    im.sync(&ctx, want_focus);
    for (0..ime.max_pending) |i| try T.expect(im.offerKey(&ctx, 'a', @intCast(10 + i), 0, true, 0));
    try T.expect(!im.offerKey(&ctx, 'a', 99, 0, true, 0)); // the caller types this one itself, after the others
    try T.expectEqual(@as(usize, ime.max_pending), ctx.ev.items.len);
    for (ctx.ev.items, 0..) |e, i| try T.expectEqual(@as(u8, @intCast(10 + i)), e.key_text.keycode);
}

test "ime: an error from the daemon is an unhandled key" {
    var env = try Env.isolate(T.allocator);
    defer env.restore();
    const f = try startFake(&env, .fcitx);
    defer f.stop();
    try f.answer(&.{.{ .fail = true }});
    var im: ime.Ime = .{ .alloc = T.allocator };
    defer im.deinit();
    var ctx: Ctx = .{};
    defer ctx.deinit();
    im.sync(&ctx, want_focus);
    try T.expect(im.offerKey(&ctx, 'a', 38, 0, true, 0));
    try pumpUntil(&im, &ctx, 1);
    try T.expectEqual(@as(u8, 38), ctx.ev.items[0].key_text.keycode);
}

test "ime: the composition is reported only when asked for, whole, and cleared before a commit; the capability says which" {
    for ([_]ime.Flavor{ .fcitx, .ibus }) |flavor| for ([_]bool{ true, false }) |preedit| {
        var env = try Env.isolate(T.allocator);
        defer env.restore();
        const f = try startFake(&env, flavor);
        defer f.stop();
        try f.answer(&.{.{ .handled = true, .preedit = "にほん" }});
        var im: ime.Ime = .{ .alloc = T.allocator, .want_preedit = preedit };
        defer im.deinit();
        var ctx: Ctx = .{};
        defer ctx.deinit();
        im.sync(&ctx, want_focus);
        try waitCount(f, .caps, 1);
        const caps: u64 = if (flavor == .fcitx) (if (preedit) 0x12 else 0) else (if (preedit) 9 else 8);
        try T.expectEqual(caps, f.last(.caps).?);

        try T.expect(im.offerKey(&ctx, 'n', 38, 0, true, 0));
        try waitCount(f, .key, 1);
        sleepMs(50);
        im.service(&ctx);
        try f.emitCommit("日本");
        // The commit's two characters, and before them the composition and its clearing when composing is shown.
        try pumpUntil(&im, &ctx, if (preedit) 4 else 2);
        var i: usize = 0;
        if (preedit) {
            const p = ctx.ev.items[0].preedit;
            try T.expectEqualStrings("にほん", p.text());
            try T.expectEqual(input.PreeditRange{ .start = 9, .end = 9 }, p.cursor.?);
            try T.expect(ctx.ev.items[1].preedit.isEmpty()); // cleared before the commit's text
            i = 2;
        }
        try T.expectEqual(@as(u21, 0x65E5), ctx.ev.items[i].text);
        try T.expectEqual(@as(u21, 0x672C), ctx.ev.items[i + 1].text);
        try T.expectEqual(i + 2, ctx.ev.items.len);
    };
}

test "ime: losing focus commits the composition showing, and one the daemon clears is an empty one" {
    for ([_]ime.Flavor{ .fcitx, .ibus }) |flavor| {
        var env = try Env.isolate(T.allocator);
        defer env.restore();
        const f = try startFake(&env, flavor);
        defer f.stop();
        var im: ime.Ime = .{ .alloc = T.allocator, .want_preedit = true };
        defer im.deinit();
        var ctx: Ctx = .{};
        defer ctx.deinit();
        im.sync(&ctx, want_focus);
        try f.emitNoise(); // neither a call nor an unknown signal is anything to the window
        try f.emitPreedit("ab", 1);
        try pumpUntil(&im, &ctx, 1);
        try T.expectEqual(input.PreeditRange{ .start = 1, .end = 1 }, ctx.ev.items[0].preedit.cursor.?);
        // The window lost the focus with text input on: the composition is cleared and kept as text.
        im.sync(&ctx, .{ .focus = false, .caret_gen = 1, .caret = .{} });
        try T.expectEqual(@as(usize, 4), ctx.ev.items.len);
        try T.expect(ctx.ev.items[1].preedit.isEmpty());
        try T.expectEqual(@as(u21, 'a'), ctx.ev.items[2].text);
        try T.expectEqual(@as(u21, 'b'), ctx.ev.items[3].text);
        im.sync(&ctx, .{ .focus = false, .caret_gen = 1, .caret = .{} });
        try T.expectEqual(@as(usize, 4), ctx.ev.items.len); // once
        try waitCount(f, .focus_out, 1);

        im.sync(&ctx, want_focus);
        sleepMs(ime.cancel_discard_ms + 10); // past the reset's discard window
        try f.emitPreedit("c", 0);
        try pumpUntil(&im, &ctx, 5);
        try f.emitPreedit("", -1);
        try pumpUntil(&im, &ctx, 6);
        try T.expect(ctx.ev.items[5].preedit.isEmpty());
    }
}

test "ime: losing focus commits the daemon's whole composition, not the preedit's clipped copy" {
    for ([_]ime.Flavor{ .fcitx, .ibus }) |flavor| {
        var env = try Env.isolate(T.allocator);
        defer env.restore();
        const f = try startFake(&env, flavor);
        defer f.stop();
        var im: ime.Ime = .{ .alloc = T.allocator, .want_preedit = true };
        defer im.deinit();
        var ctx: Ctx = .{};
        defer ctx.deinit();
        im.sync(&ctx, want_focus);
        const n = input.max_preedit_bytes / 3 + 20; // past the clip
        const long: [3 * n]u8 = @bitCast(@as([n][3]u8, @splat("한".*)));
        try f.emitPreedit(&long, 0);
        try pumpUntil(&im, &ctx, 1);
        try T.expect(ctx.ev.items[0].preedit.text().len < long.len);
        im.sync(&ctx, .{ .focus = false, .caret_gen = 1, .caret = .{} });
        try T.expectEqual(@as(usize, 2 + n), ctx.ev.items.len);
        for (ctx.ev.items[2..]) |e| try T.expectEqual(@as(u21, 0xD55C), e.text);
    }
}

test "ime: a cancel is applied when the window's origin cannot be had" {
    for ([_]ime.Flavor{ .fcitx, .ibus }) |flavor| {
        var env = try Env.isolate(T.allocator);
        defer env.restore();
        const f = try startFake(&env, flavor);
        defer f.stop();
        var im: ime.Ime = .{ .alloc = T.allocator, .want_preedit = true };
        defer im.deinit();
        var ctx: Ctx = .{ .origin = null };
        defer ctx.deinit();
        im.sync(&ctx, want_focus);
        try waitCount(f, .focus_in, 1);
        var cancel = want_focus;
        cancel.cancel_gen = 1;
        im.sync(&ctx, cancel);
        try waitCount(f, .reset, 1);
        try T.expectEqual(@as(?[4]i32, null), f.last(.cursor)); // and the caret is still owed
    }
}

test "ime: the fake's preedit caret is a byte offset for both flavours, in emitPreedit and in an answer" {
    for ([_]ime.Flavor{ .fcitx, .ibus }) |flavor| {
        var env = try Env.isolate(T.allocator);
        defer env.restore();
        const f = try startFake(&env, flavor);
        defer f.stop();
        try f.answer(&.{.{ .handled = true, .preedit = "にほん", .cursor = 6 }});
        var im: ime.Ime = .{ .alloc = T.allocator, .want_preedit = true };
        defer im.deinit();
        var ctx: Ctx = .{};
        defer ctx.deinit();
        im.sync(&ctx, want_focus);
        try f.emitPreedit("にほん", 3);
        try pumpUntil(&im, &ctx, 1);
        try T.expectEqualStrings("にほん", ctx.ev.items[0].preedit.text());
        try T.expectEqual(input.PreeditRange{ .start = 3, .end = 3 }, ctx.ev.items[0].preedit.cursor.?);
        try T.expect(im.offerKey(&ctx, 'n', 38, 0, true, 0));
        try pumpUntil(&im, &ctx, 2);
        try T.expectEqual(input.PreeditRange{ .start = 6, .end = 6 }, ctx.ev.items[1].preedit.cursor.?);
    }
}

test "ime: a child process started with the fake's address in its environment reaches the fake" {
    for ([_]ime.Flavor{ .fcitx, .ibus }) |flavor| {
        var env = try Env.isolate(T.allocator);
        defer env.restore();
        const f = try startFake(&env, flavor);
        defer f.stop();
        const child = linux.fork();
        try T.expectEqual(.SUCCESS, linux.errno(child));
        if (child == 0) {
            // The child finds the daemon the way a window does, from the environment it inherited.
            var im: ime.Ime = .{ .alloc = std.heap.page_allocator, .want_preedit = true };
            var ctx: Ctx = .{};
            im.sync(&ctx, want_focus);
            linux.exit_group(if (im.client != null) 0 else 1);
        }
        var status: i32 = 0;
        _ = linux.waitpid(@intCast(child), &status, 0);
        try T.expectEqual(@as(i32, 0), status);
        try waitCount(f, .create, 1);
    }
}

test "ime: a daemon that goes away is dropped at the next key, and what was waiting types through the keymap" {
    var env = try Env.isolate(T.allocator);
    defer env.restore();
    const f = try startFake(&env, .ibus);
    var im: ime.Ime = .{ .alloc = T.allocator };
    defer im.deinit();
    var ctx: Ctx = .{};
    defer ctx.deinit();
    im.sync(&ctx, want_focus);
    try waitCount(f, .focus_in, 1);
    f.setDefault(.{ .hang = true });
    try T.expect(im.offerKey(&ctx, 'a', 38, 0, true, 0)); // never answered
    try waitCount(f, .key, 1);
    f.stop();
    var dropped = false;
    for (0..200) |_| {
        if (!im.offerKey(&ctx, 'b', 39, 0, true, 0)) {
            dropped = true;
            break;
        }
        sleepMs(5);
    }
    try T.expect(dropped);
    try T.expect(ctx.ev.items.len >= 1 and ctx.ev.items[0].key_text.keycode == 38);
    try T.expectEqual(@as(i32, -1), im.fd());
}

test "ime: a commit with bytes that are not UTF-8 types the rest" {
    var env = try Env.isolate(T.allocator);
    defer env.restore();
    const f = try startFake(&env, .fcitx);
    defer f.stop();
    var im: ime.Ime = .{ .alloc = T.allocator };
    defer im.deinit();
    var ctx: Ctx = .{};
    defer ctx.deinit();
    im.sync(&ctx, want_focus);
    try f.emitCommit(&.{ 'a', 0xff, 'b', 0xe6, 0x97 }); // a stray byte, and a character cut short
    try pumpUntil(&im, &ctx, 2);
    sleepMs(20);
    im.service(&ctx);
    try T.expectEqual(@as(usize, 2), ctx.ev.items.len);
    try T.expectEqual(@as(u21, 'a'), ctx.ev.items[0].text);
    try T.expectEqual(@as(u21, 'b'), ctx.ev.items[1].text);
}

test "ime: a daemon that cannot make a context is skipped like one that is not there" {
    var env = try Env.isolate(T.allocator);
    defer env.restore();
    const fcitx = try fake.Fake.start(T.allocator, .{ .flavor = .fcitx, .fail_create = true });
    defer fcitx.stop();
    const ibus = try fake.Fake.start(T.allocator, .{ .flavor = .ibus, .fail_create = true });
    defer ibus.stop();
    env.use(fcitx);
    env.use(ibus);
    var im: ime.Ime = .{ .alloc = T.allocator };
    defer im.deinit();
    var ctx: Ctx = .{};
    defer ctx.deinit();
    im.sync(&ctx, want_focus);
    try T.expect(im.client == null);
    try T.expectEqual(@as(usize, 1), fcitx.count(.create));
    try T.expectEqual(@as(usize, 1), ibus.count(.create)); // both were tried
}

test "ime: no daemon means no connection and the keymap path alone" {
    var env = try Env.isolate(T.allocator);
    defer env.restore();
    var im: ime.Ime = .{ .alloc = T.allocator };
    defer im.deinit();
    var ctx: Ctx = .{};
    defer ctx.deinit();
    im.sync(&ctx, want_focus);
    try T.expectEqual(@as(i32, -1), im.fd());
    try T.expect(!im.offerKey(&ctx, 'a', 38, 0, true, 0));
    im.service(&ctx);
    try T.expectEqual(@as(usize, 0), ctx.ev.items.len);
}

test "ime: fcitx5 is tried first and ibus second, and a dead address is skipped" {
    var env = try Env.isolate(T.allocator);
    defer env.restore();
    const fcitx = try fake.Fake.start(T.allocator, .{ .flavor = .fcitx });
    defer fcitx.stop();
    const ibus = try fake.Fake.start(T.allocator, .{ .flavor = .ibus });
    defer ibus.stop();
    env.use(fcitx);
    env.use(ibus);
    {
        var im: ime.Ime = .{ .alloc = T.allocator };
        defer im.deinit();
        var ctx: Ctx = .{};
        defer ctx.deinit();
        im.sync(&ctx, want_focus);
        try T.expect(im.client.?.flavor == .fcitx);
        try T.expectEqual(@as(usize, 0), ibus.count(.create));
    }
    xvfb.setEnv("DBUS_SESSION_BUS_ADDRESS", "unix:abstract=wgz-no-such-bus"); // fcitx5 is not running
    var im: ime.Ime = .{ .alloc = T.allocator };
    defer im.deinit();
    var ctx: Ctx = .{};
    defer ctx.deinit();
    im.sync(&ctx, want_focus);
    try T.expect(im.client.?.flavor == .ibus);
}

test "ime: discovery and setup share one budget, so a fcitx5 that hangs leaves ibus the rest of it" {
    var env = try Env.isolate(T.allocator);
    defer env.restore();
    const fcitx = try fake.Fake.start(T.allocator, .{ .flavor = .fcitx, .silent = true });
    defer fcitx.stop();
    const ibus = try fake.Fake.start(T.allocator, .{ .flavor = .ibus });
    defer ibus.stop();
    env.use(fcitx);
    env.use(ibus);
    var im: ime.Ime = .{ .alloc = T.allocator };
    defer im.deinit();
    var ctx: Ctx = .{};
    defer ctx.deinit();
    // On the virtual clock only the waits take time, so the bounds hold however slowly the code between them runs.
    dbus.virtual_ms = 0;
    defer dbus.virtual_ms = null;
    im.sync(&ctx, want_focus);
    const took = dbus.nowMs();
    try T.expect(im.client.?.flavor == .ibus);
    try T.expect(took >= ime.fcitx_budget_ms); // fcitx5 was given its share
    try T.expect(took <= ime.timeout_ms); // not its own second on top
}

test "ime: when every daemon hangs, setup as a whole still ends within the one budget" {
    var env = try Env.isolate(T.allocator);
    defer env.restore();
    const fcitx = try fake.Fake.start(T.allocator, .{ .flavor = .fcitx, .silent = true });
    defer fcitx.stop();
    const ibus = try fake.Fake.start(T.allocator, .{ .flavor = .ibus, .silent = true });
    defer ibus.stop();
    env.use(fcitx);
    env.use(ibus);
    var im: ime.Ime = .{ .alloc = T.allocator };
    defer im.deinit();
    var ctx: Ctx = .{};
    defer ctx.deinit();
    // On the virtual clock only the waits take time: fcitx5's ends at its share, ibus's at the end of the budget, to the ms.
    dbus.virtual_ms = 0;
    defer dbus.virtual_ms = null;
    im.sync(&ctx, want_focus);
    try T.expect(im.client == null);
    try T.expectEqual(@as(u64, ime.timeout_ms), dbus.nowMs());
}
