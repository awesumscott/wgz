//! A small D-Bus client in Zig, for the IME daemons (`ime.zig`): `EXTERNAL` authentication over a unix socket, the message framing,
//! and marshalling for the signatures those daemons use (little endian only). No libdbus. Everything is bounded: a message is at
//! most `max_message` bytes, a connection reads into one buffer, and every wait takes a deadline.
const std = @import("std");
const linux = std.os.linux;
const x11 = @import("x11.zig");

/// What the D-Bus client fails with.
pub const Error = error{
    OutOfMemory,
    /// The address names no transport this client speaks (`unix:path=` and `unix:abstract=`).
    BadAddress,
    /// The socket could not be reached.
    ConnectFailed,
    /// The peer refused `EXTERNAL` authentication.
    AuthFailed,
    /// The peer did not answer in time.
    Timeout,
    /// The peer hung up.
    ConnectionClosed,
    /// Bytes that are not a well formed message, or a body that does not match its signature.
    ProtocolError,
    /// A message does not fit in `max_message`.
    TooLarge,
};

/// The largest message sent or received, which is the size of a connection's read buffer.
pub const max_message = 64 * 1024;

/// The kind of a message.
pub const Kind = enum(u8) { method_call = 1, method_return = 2, err = 3, signal = 4 };

/// Header flag: the sender wants no reply to this call.
pub const flag_no_reply = 1;

/// When set, the clock `nowMs` reads instead of the monotonic one (a test of the deadlines sets it). It moves only while a
/// connection waits for its socket: to the wait's deadline when the wait times out, else by the time the wait blocked. Time
/// spent running code between the waits does not pass on it, so it measures what the deadlines allow, not how fast the code
/// runs (slow under coverage or load).
pub var virtual_ms: ?u64 = null;

/// Milliseconds on the clock every deadline is in: `virtual_ms` when set, else the monotonic clock.
pub fn nowMs() u64 {
    return virtual_ms orelse monotonicMs();
}

fn monotonicMs() u64 {
    var ts: linux.timespec = undefined;
    _ = linux.clock_gettime(.MONOTONIC, &ts);
    return @as(u64, @intCast(ts.sec)) * 1000 + @as(u64, @intCast(ts.nsec)) / 1_000_000;
}

fn alignUp(n: usize, a: usize) usize {
    return (n + a - 1) & ~(a - 1);
}

// ---------------------------------------------------------------- address

/// The first `unix:path=` or `unix:abstract=` entry of a D-Bus address (`;` separates entries, `,` the key=value pairs of one,
/// `%xx` escapes a byte), unescaped into `buf`.
pub fn parseAddress(addr: []const u8, buf: *[108]u8) Error!x11.Address {
    var entries = std.mem.splitScalar(u8, addr, ';');
    while (entries.next()) |entry| {
        const colon = std.mem.indexOfScalar(u8, entry, ':') orelse continue;
        if (!std.mem.eql(u8, entry[0..colon], "unix")) continue;
        var pairs = std.mem.splitScalar(u8, entry[colon + 1 ..], ',');
        while (pairs.next()) |pair| {
            const eq = std.mem.indexOfScalar(u8, pair, '=') orelse continue;
            const abstract = std.mem.eql(u8, pair[0..eq], "abstract");
            if (!abstract and !std.mem.eql(u8, pair[0..eq], "path")) continue;
            const n = try unescape(pair[eq + 1 ..], buf);
            return if (abstract) .{ .abstract = buf[0..n] } else .{ .unix = buf[0..n] };
        }
    }
    return error.BadAddress;
}

fn unescape(s: []const u8, out: *[108]u8) Error!usize {
    var n: usize = 0;
    var i: usize = 0;
    while (i < s.len) : (n += 1) {
        if (n >= out.len - 1) return error.BadAddress;
        if (s[i] == '%') {
            if (i + 3 > s.len) return error.BadAddress;
            out[n] = std.fmt.parseInt(u8, s[i + 1 ..][0..2], 16) catch return error.BadAddress;
            i += 3;
        } else {
            out[n] = s[i];
            i += 1;
        }
    }
    return n;
}

// ---------------------------------------------------------------- marshalling

/// Writes values in the wire format into a caller's buffer. Alignment is relative to the buffer start, so a body is built in a
/// buffer of its own (a body starts on an 8-byte boundary of its message).
pub const Builder = struct {
    buf: []u8,
    len: usize = 0,

    /// Pads with zeros to a multiple of `a`.
    pub fn pad(self: *Builder, a: usize) Error!void {
        const to = alignUp(self.len, a);
        if (to > self.buf.len) return error.TooLarge;
        @memset(self.buf[self.len..to], 0);
        self.len = to;
    }

    /// Appends raw bytes.
    pub fn raw(self: *Builder, bytes: []const u8) Error!void {
        if (self.len + bytes.len > self.buf.len) return error.TooLarge;
        @memcpy(self.buf[self.len..][0..bytes.len], bytes);
        self.len += bytes.len;
    }

    /// `y`.
    pub fn byte(self: *Builder, v: u8) Error!void {
        try self.raw(&.{v});
    }

    /// `u`.
    pub fn u32_(self: *Builder, v: u32) Error!void {
        try self.pad(4);
        try self.raw(&std.mem.toBytes(std.mem.nativeToLittle(u32, v)));
    }

    /// `i`.
    pub fn i32_(self: *Builder, v: i32) Error!void {
        try self.u32_(@bitCast(v));
    }

    /// `t`.
    pub fn u64_(self: *Builder, v: u64) Error!void {
        try self.pad(8);
        try self.raw(&std.mem.toBytes(std.mem.nativeToLittle(u64, v)));
    }

    /// `b`.
    pub fn boolean(self: *Builder, v: bool) Error!void {
        try self.u32_(@intFromBool(v));
    }

    /// `s` and `o`.
    pub fn string(self: *Builder, s: []const u8) Error!void {
        try self.u32_(@intCast(s.len));
        try self.raw(s);
        try self.byte(0);
    }

    /// `g`.
    pub fn signature(self: *Builder, s: []const u8) Error!void {
        try self.byte(@intCast(s.len));
        try self.raw(s);
        try self.byte(0);
    }

    /// Starts an array whose elements align to `elem_align`; `endArray` takes the returned mark.
    pub fn beginArray(self: *Builder, elem_align: usize) Error!ArrayMark {
        try self.u32_(0);
        const len_pos = self.len - 4;
        try self.pad(elem_align);
        return .{ .len_pos = len_pos, .start = self.len };
    }

    /// Writes the byte length of the array begun at `mark`.
    pub fn endArray(self: *Builder, mark: ArrayMark) void {
        std.mem.writeInt(u32, self.buf[mark.len_pos..][0..4], @intCast(self.len - mark.start), .little);
    }
};

/// Where an array being built starts, for `Builder.endArray`.
pub const ArrayMark = struct { len_pos: usize, start: usize };

/// Reads values in the wire format from a message body (or a whole message).
pub const Reader = struct {
    data: []const u8,
    pos: usize = 0,

    /// Skips padding to a multiple of `a`.
    pub fn pad(self: *Reader, a: usize) Error!void {
        self.pos = alignUp(self.pos, a);
        if (self.pos > self.data.len) return error.ProtocolError;
    }

    fn take(self: *Reader, n: usize) Error![]const u8 {
        if (self.pos + n > self.data.len) return error.ProtocolError;
        defer self.pos += n;
        return self.data[self.pos..][0..n];
    }

    /// `y`.
    pub fn byte(self: *Reader) Error!u8 {
        return (try self.take(1))[0];
    }

    /// `u`.
    pub fn u32_(self: *Reader) Error!u32 {
        try self.pad(4);
        return std.mem.readInt(u32, (try self.take(4))[0..4], .little);
    }

    /// `i`.
    pub fn i32_(self: *Reader) Error!i32 {
        return @bitCast(try self.u32_());
    }

    /// `b`.
    pub fn boolean(self: *Reader) Error!bool {
        return (try self.u32_()) != 0;
    }

    /// `s` and `o`: the bytes without the terminator.
    pub fn string(self: *Reader) Error![]const u8 {
        const n = try self.u32_();
        const s = try self.take(@as(usize, n) + 1);
        if (s[n] != 0) return error.ProtocolError;
        return s[0..n];
    }

    /// `g`.
    pub fn signature(self: *Reader) Error![]const u8 {
        const n = try self.byte();
        const s = try self.take(@as(usize, n) + 1);
        if (s[n] != 0) return error.ProtocolError;
        return s[0..n];
    }

    /// Starts an array: its byte length, with the reader at the first element (after padding to `elem_align`).
    pub fn beginArray(self: *Reader, elem_align: usize) Error!usize {
        const n = try self.u32_();
        try self.pad(elem_align);
        if (self.pos + n > self.data.len) return error.ProtocolError;
        return n;
    }

    /// Skips one value of the complete type at the start of `sig`; returns how many characters of `sig` that type takes.
    pub fn skip(self: *Reader, sig: []const u8) Error!usize {
        if (sig.len == 0) return error.ProtocolError;
        const c = sig[0];
        switch (c) {
            'y' => _ = try self.take(1),
            'n', 'q' => {
                try self.pad(2);
                _ = try self.take(2);
            },
            'b', 'i', 'u', 'h' => _ = try self.u32_(),
            'x', 't', 'd' => {
                try self.pad(8);
                _ = try self.take(8);
            },
            's', 'o' => _ = try self.string(),
            'g' => _ = try self.signature(),
            'v' => {
                const inner = try self.signature();
                if (try typeLen(inner) != inner.len) return error.ProtocolError;
                _ = try self.skip(inner);
            },
            'a' => {
                const elem = sig[1..];
                const n = try self.beginArray(alignOf(elem[0..@min(1, elem.len)]));
                _ = try self.take(n);
            },
            '(', '{' => {
                try self.pad(8);
                var i: usize = 1;
                while (i < sig.len and sig[i] != ')' and sig[i] != '}') i += try self.skip(sig[i..]);
                if (i >= sig.len) return error.ProtocolError;
            },
            else => return error.ProtocolError,
        }
        return try typeLen(sig);
    }
};

fn alignOf(sig: []const u8) usize {
    if (sig.len == 0) return 1;
    return switch (sig[0]) {
        'n', 'q' => 2,
        'b', 'i', 'u', 'h', 's', 'o', 'a' => 4,
        'x', 't', 'd', '(', '{' => 8,
        else => 1,
    };
}

/// How many characters the complete type at the start of `sig` takes.
pub fn typeLen(sig: []const u8) Error!usize {
    if (sig.len == 0) return error.ProtocolError;
    switch (sig[0]) {
        'a' => return 1 + try typeLen(sig[1..]),
        '(', '{' => {
            var i: usize = 1;
            while (i < sig.len and sig[i] != ')' and sig[i] != '}') i += try typeLen(sig[i..]);
            if (i >= sig.len) return error.ProtocolError;
            return i + 1;
        },
        else => return 1,
    }
}

// ---------------------------------------------------------------- messages

/// The header of a message, what `encode` writes and `parse` reads.
pub const Header = struct {
    kind: Kind,
    flags: u8 = 0,
    serial: u32 = 0,
    path: ?[]const u8 = null,
    interface: ?[]const u8 = null,
    member: ?[]const u8 = null,
    error_name: ?[]const u8 = null,
    reply_serial: ?u32 = null,
    destination: ?[]const u8 = null,
    sender: ?[]const u8 = null,
    /// The body's signature.
    signature: []const u8 = "",
};

/// A parsed message; the slices point into the buffer it was parsed from.
pub const Message = struct {
    header: Header,
    body: []const u8,

    /// A reader at the start of the body.
    pub fn reader(self: Message) Reader {
        return .{ .data = self.body };
    }

    /// Whether this is the signal `member` of `interface`.
    pub fn isSignal(self: Message, interface: []const u8, member: []const u8) bool {
        const h = self.header;
        return h.kind == .signal and std.mem.eql(u8, h.interface orelse "", interface) and std.mem.eql(u8, h.member orelse "", member);
    }
};

fn field(out: *Builder, code: u8, ty: []const u8, value: []const u8) Error!void {
    try out.pad(8);
    try out.byte(code);
    try out.signature(ty);
    if (ty[0] == 'g') try out.signature(value) else try out.string(value);
}

/// Writes one message, header and `body`, into `out`.
pub fn encode(out: *Builder, h: Header, body: []const u8) Error!void {
    try out.raw(&.{ 'l', @backingInt(h.kind), h.flags, 1 });
    try out.u32_(@intCast(body.len));
    try out.u32_(h.serial);
    const arr = try out.beginArray(8);
    if (h.path) |v| try field(out, 1, "o", v);
    if (h.interface) |v| try field(out, 2, "s", v);
    if (h.member) |v| try field(out, 3, "s", v);
    if (h.error_name) |v| try field(out, 4, "s", v);
    if (h.reply_serial) |v| {
        try out.pad(8);
        try out.byte(5);
        try out.signature("u");
        try out.u32_(v);
    }
    if (h.destination) |v| try field(out, 6, "s", v);
    if (h.sender) |v| try field(out, 7, "s", v);
    if (h.signature.len > 0) try field(out, 8, "g", h.signature);
    out.endArray(arr);
    try out.pad(8);
    try out.raw(body);
}

/// The length of the message at the start of `b`, or null when its header is not all there yet.
pub fn frameLen(b: []const u8) Error!?usize {
    if (b.len < 16) return null;
    if (b[0] != 'l' or b[3] != 1) return error.ProtocolError;
    const body = std.mem.readInt(u32, b[4..8], .little);
    const fields = std.mem.readInt(u32, b[12..16], .little);
    const total = 16 + alignUp(fields, 8) + @as(usize, body);
    if (total > max_message) return error.TooLarge;
    return total;
}

/// Parses the one whole message `b` (its length is `frameLen`).
pub fn parse(b: []const u8) Error!Message {
    const total = (try frameLen(b)) orelse return error.ProtocolError;
    if (total != b.len) return error.ProtocolError;
    const kind = std.enums.fromInt(Kind, b[1]) orelse return error.ProtocolError;
    var h: Header = .{ .kind = kind, .flags = b[2], .serial = std.mem.readInt(u32, b[8..12], .little) };
    var r: Reader = .{ .data = b, .pos = 12 };
    const fields_len = try r.u32_();
    try r.pad(8);
    const end = r.pos + fields_len;
    while (r.pos < end) {
        try r.pad(8);
        const code = try r.byte();
        const sig = try r.signature();
        if (sig.len != 1) return error.ProtocolError;
        switch (code) {
            1, 2, 3, 4, 6, 7 => {
                if (sig[0] != 's' and sig[0] != 'o') return error.ProtocolError;
                const s = try r.string();
                switch (code) {
                    1 => h.path = s,
                    2 => h.interface = s,
                    3 => h.member = s,
                    4 => h.error_name = s,
                    6 => h.destination = s,
                    else => h.sender = s,
                }
            },
            5 => h.reply_serial = try r.u32_(),
            8 => h.signature = try r.signature(),
            else => _ = try r.skip(sig),
        }
    }
    const body_start = alignUp(end, 8);
    if (body_start > b.len) return error.ProtocolError;
    return .{ .header = h, .body = b[body_start..] };
}

// ---------------------------------------------------------------- connection

/// A connection to a message bus (or to an IME daemon's own bus). Setup (`open`, calls awaited with `call`) blocks up to its
/// deadlines; after that the socket is polled by its owner (`fd`, `readAvailable`, `next`).
pub const Conn = struct {
    alloc: std.mem.Allocator,
    fd: i32,
    serial: u32 = 0,
    rx: []u8,
    rx_len: usize = 0,
    /// Bytes of the message `next` returned last, dropped by the next call.
    rx_taken: usize = 0,

    /// Connects to the first usable entry of `address`, authenticates with `EXTERNAL` as this process's user, and says `Hello`
    /// to the bus. All of it within `timeout_ms`.
    pub fn open(alloc: std.mem.Allocator, address: []const u8, timeout_ms: u32) Error!Conn {
        const deadline = nowMs() + timeout_ms;
        var abuf: [108]u8 = undefined;
        const a = try parseAddress(address, &abuf);
        var peer: [16]u8 = undefined;
        const reached = x11.connectAddress(a, timeout_ms, &peer) catch return error.ConnectFailed;
        errdefer _ = linux.close(reached.fd);
        const rx = try alloc.alloc(u8, max_message);
        errdefer alloc.free(rx);
        var c: Conn = .{ .alloc = alloc, .fd = reached.fd, .rx = rx };
        try c.authenticate(deadline);
        const m = try c.call(.{ .kind = .method_call, .destination = "org.freedesktop.DBus", .path = "/org/freedesktop/DBus", .interface = "org.freedesktop.DBus", .member = "Hello" }, "", deadline);
        if (m.header.kind != .method_return) return error.AuthFailed;
        return c;
    }

    /// Closes the socket and frees the buffer.
    pub fn deinit(self: *Conn) void {
        _ = linux.close(self.fd);
        self.alloc.free(self.rx);
    }

    fn authenticate(self: *Conn, deadline: u64) Error!void {
        var line: [64]u8 = undefined;
        var uid_buf: [16]u8 = undefined;
        const uid = std.fmt.bufPrint(&uid_buf, "{d}", .{linux.getuid()}) catch unreachable;
        var hex: [32]u8 = undefined;
        const h = std.fmt.bufPrint(&hex, "{x}", .{uid}) catch unreachable;
        const msg = std.fmt.bufPrint(&line, "\x00AUTH EXTERNAL {s}\r\n", .{h}) catch unreachable;
        try self.sendAll(msg, deadline);
        // The answer is one line; whatever follows it stays in the buffer.
        while (true) {
            if (std.mem.indexOf(u8, self.rx[0..self.rx_len], "\r\n")) |i| {
                const ok = std.mem.startsWith(u8, self.rx[0..i], "OK ");
                std.mem.copyForwards(u8, self.rx[0 .. self.rx_len - i - 2], self.rx[i + 2 .. self.rx_len]);
                self.rx_len -= i + 2;
                if (!ok) return error.AuthFailed;
                break;
            }
            if (self.rx_len > 256) return error.AuthFailed;
            try self.fill(deadline);
        }
        try self.sendAll("BEGIN\r\n", deadline);
    }

    /// Waits until the socket has something to read, up to `deadline`, and reads it.
    fn fill(self: *Conn, deadline: u64) Error!void {
        while (true) {
            if (try self.recvOnce()) return;
            const now = nowMs();
            if (now >= deadline) return error.Timeout;
            waitFor(self.fd, linux.POLL.IN, now, deadline);
        }
    }

    /// Waits until `fd` is ready for `events` or the clock, which read `now`, reaches `deadline`; on the virtual clock
    /// (`virtual_ms`) the wait moves it.
    fn waitFor(fd: i32, events: i16, now: u64, deadline: u64) void {
        var p = [_]linux.pollfd{.{ .fd = fd, .events = events }};
        const ms: i32 = @intCast(@min(deadline - now, std.math.maxInt(i32)));
        const virtual = virtual_ms orelse {
            _ = linux.poll(&p, 1, ms);
            return;
        };
        const t0 = monotonicMs();
        const n = linux.poll(&p, 1, ms);
        virtual_ms = if (n == 0) deadline else @min(deadline, virtual + (monotonicMs() - t0));
    }

    /// One non-blocking read into the buffer; false when there was nothing.
    fn recvOnce(self: *Conn) Error!bool {
        // Every caller leaves room: `readAvailable` stops at a full buffer, and `next` has taken or refused (`TooLarge`) what
        // would fill it before `fill` reads.
        std.debug.assert(self.rx_len < self.rx.len);
        const rc = linux.recvfrom(self.fd, self.rx[self.rx_len..].ptr, self.rx.len - self.rx_len, linux.MSG.DONTWAIT, null, null);
        switch (linux.errno(rc)) {
            .SUCCESS => {
                if (rc == 0) return error.ConnectionClosed;
                self.rx_len += rc;
                return true;
            },
            // A non-blocking read never sleeps, so a signal does not break it; were it to, the caller polls again.
            .INTR, .AGAIN => return false,
            else => return error.ConnectionClosed,
        }
    }

    /// Reads whatever is waiting, without blocking, as far as the buffer has room: what does not fit stays in the socket, which
    /// stays readable, for a later call once `next` has taken messages out.
    pub fn readAvailable(self: *Conn) Error!void {
        // Make room first: the message handed out last is done with.
        self.dropTaken();
        while (self.rx_len < self.rx.len and try self.recvOnce()) {}
    }

    fn dropTaken(self: *Conn) void {
        if (self.rx_taken == 0) return;
        std.mem.copyForwards(u8, self.rx[0 .. self.rx_len - self.rx_taken], self.rx[self.rx_taken..self.rx_len]);
        self.rx_len -= self.rx_taken;
        self.rx_taken = 0;
    }

    /// The next whole message that has been read, or null. Valid until the next call. A message longer than the buffer is
    /// `TooLarge`.
    pub fn next(self: *Conn) Error!?Message {
        self.dropTaken();
        const n = (try frameLen(self.rx[0..self.rx_len])) orelse return null;
        if (n > self.rx.len) return error.TooLarge;
        if (n > self.rx_len) return null;
        const m = try parse(self.rx[0..n]);
        self.rx_taken = n;
        return m;
    }

    /// Writes all of `bytes`, waiting for a slow reader no longer than `deadline`.
    pub fn sendAll(self: *Conn, bytes: []const u8, deadline: u64) Error!void {
        var off: usize = 0;
        while (off < bytes.len) {
            const rc = linux.sendto(self.fd, bytes[off..].ptr, bytes.len - off, linux.MSG.NOSIGNAL | linux.MSG.DONTWAIT, null, 0);
            switch (linux.errno(rc)) {
                .SUCCESS => off += rc,
                .INTR => {},
                .AGAIN => {
                    const now = nowMs();
                    if (now >= deadline) return error.Timeout;
                    waitFor(self.fd, linux.POLL.OUT, now, deadline);
                },
                else => return error.ConnectionClosed,
            }
        }
    }

    /// Sends the message with a fresh serial and returns the serial.
    pub fn send(self: *Conn, h: Header, body: []const u8, deadline: u64) Error!u32 {
        self.serial += 1;
        var buf: [4096]u8 = undefined;
        var out: Builder = .{ .buf = &buf };
        var hh = h;
        hh.serial = self.serial;
        try encode(&out, hh, body);
        try self.sendAll(out.buf[0..out.len], deadline);
        return self.serial;
    }

    /// Sends a method call and waits for its reply, which is a `method_return` or an `err` message; anything else that arrives
    /// meanwhile is dropped. Valid until the next call on the connection.
    pub fn call(self: *Conn, h: Header, body: []const u8, deadline: u64) Error!Message {
        var hh = h;
        hh.kind = .method_call;
        const serial = try self.send(hh, body, deadline);
        while (true) {
            while (try self.next()) |m| {
                if (m.header.reply_serial == serial and (m.header.kind == .method_return or m.header.kind == .err)) return m;
            }
            try self.fill(deadline);
        }
    }
};
