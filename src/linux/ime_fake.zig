//! A fake IME daemon, exported as `wgz.linux.testing.ime`: a D-Bus peer on a private abstract socket that speaks the bus's own
//! methods (`Hello`, `AddMatch`) and either fcitx5's or ibus's input context interface, records what the client sent, and answers
//! keys from a script (handled or not, with a commit or a composition, after a delay, or never). It runs on a thread of its own, so
//! a test drives the window while it answers.
//!
//! A window finds it the way it finds a real daemon, through the environment: `Env.use` sets `DBUS_SESSION_BUS_ADDRESS` (fcitx
//! flavour) or `IBUS_ADDRESS` (ibus flavour) to `Fake.address`, after `Env.isolate` emptied both and pointed `XDG_CONFIG_HOME`
//! where there is no ibus address file. The window reads them when it first needs the daemon (the pump after the first
//! `setTextInput(true)` with focus) and again `retry_ms` after a failure, so set them before that. The address is an abstract
//! socket, so a child process started with the variable reaches a fake in its parent. Nothing here depends on `std.testing`: a
//! harness executable may use it as well as a test.
const std = @import("std");
const linux = std.os.linux;
const dbus = @import("dbus.zig");
const ime = @import("ime.zig");
const xvfb = @import("xvfb.zig");
const sync = @import("wgz_input").sync;

/// Which daemon the fake plays: fcitx5 on a session bus, or ibus on its own bus.
pub const Flavor = ime.Flavor;

/// How long after a failure (no daemon, or one dropped) a window tries to connect again, which is when it reads the environment
/// again.
pub const retry_ms = ime.retry_ms;

/// The environment variables that decide which daemon a window reaches, saved, pointed at fakes, and put back. Unset values are
/// set empty, which wgz reads as unset.
pub const Env = struct {
    const names = [_][*:0]const u8{ "DBUS_SESSION_BUS_ADDRESS", "IBUS_ADDRESS", "XDG_CONFIG_HOME" };
    alloc: std.mem.Allocator,
    saved: [names.len]?[:0]u8,

    /// Saves the three variables and sets them to name no daemon at all: both addresses empty, and `XDG_CONFIG_HOME` a directory
    /// that does not exist, so neither a real session bus nor the user's ibus address file is reached.
    pub fn isolate(alloc: std.mem.Allocator) !Env {
        var g: Env = .{ .alloc = alloc, .saved = @splat(null) };
        errdefer g.free();
        for (names, 0..) |n, i| {
            if (std.c.getenv(n)) |v| g.saved[i] = try alloc.dupeSentinel(u8, std.mem.span(v), 0);
        }
        xvfb.setEnv("DBUS_SESSION_BUS_ADDRESS", "");
        xvfb.setEnv("IBUS_ADDRESS", "");
        xvfb.setEnv("XDG_CONFIG_HOME", "/nonexistent/wgz-ime-test");
        return g;
    }

    /// Makes `f` the session bus (fcitx flavour) or ibus's bus (ibus flavour).
    pub fn use(_: *Env, f: *const Fake) void {
        var buf: [128:0]u8 = undefined;
        const a = f.address(&buf);
        buf[a.len] = 0;
        xvfb.setEnv(if (f.opts.flavor == .fcitx) "DBUS_SESSION_BUS_ADDRESS" else "IBUS_ADDRESS", &buf);
    }

    /// Puts the three variables back as `isolate` found them.
    pub fn restore(self: *Env) void {
        for (names, 0..) |n, i| xvfb.restoreEnv(n, self.saved[i]);
        self.free();
    }

    fn free(self: *Env) void {
        for (&self.saved) |*s| if (s.*) |v| {
            self.alloc.free(v);
            s.* = null;
        };
    }
};

/// What the daemon does with one key.
pub const Answer = struct {
    handled: bool = false,
    /// Text it commits before answering.
    commit: []const u8 = "",
    /// A composition it sends before answering (null sends none).
    preedit: ?[]const u8 = null,
    /// The caret in `preedit`, a byte offset for both flavours; null puts it at the end.
    cursor: ?u32 = null,
    /// How long it waits before answering.
    delay_ms: u32 = 0,
    /// Never answers this key or any later message.
    hang: bool = false,
    /// Answers with an error.
    fail: bool = false,
};

/// A key as the client sent it.
pub const KeyRec = struct {
    /// The X keysym.
    keyval: u32,
    /// The X keycode (fcitx) or the evdev code (ibus).
    keycode: u32,
    /// The X modifier state, without ibus's release bit.
    state: u32,
    release: bool,
};

/// One thing the client did.
pub const Record = union(enum) {
    /// `CreateInputContext`.
    create,
    /// The capabilities set: fcitx5's `CapabilityFlag` bits, or ibus's.
    caps: u64,
    focus_in,
    focus_out,
    /// `Reset`: drop the composition in progress.
    reset,
    /// The caret rectangle: x, y, width, height in root coordinates.
    cursor: [4]i32,
    key: KeyRec,
    /// The input context destroyed.
    destroy,
};

/// Which of the daemon's two faces and what it does about the handshake.
pub const Options = struct {
    flavor: Flavor = .fcitx,
    /// Answers the authentication with `REJECTED`.
    reject_auth: bool = false,
    /// Accepts connections and says nothing.
    silent: bool = false,
    /// Answers `CreateInputContext` with an error.
    fail_create: bool = false,
    /// `Reset` and `FocusOut` commit the composition the fake last sent (and then clear it), as an ibus engine in commit mode
    /// does.
    reset_commits: bool = false,
};

var next_name: std.atomic.Value(u32) = .init(0);

/// The fake daemon. Its fields are its own; a test reads it through the methods.
pub const Fake = struct {
    alloc: std.mem.Allocator,
    opts: Options,
    listen_fd: i32,
    wake_fd: i32,
    thread: std.Thread = undefined,
    stopping: std.atomic.Value(bool) = .init(false),
    name: [48]u8 = undefined,
    name_len: usize = 0,
    mu: sync.Mutex = .{},
    log: std.ArrayList(Record) = .empty,
    script: std.ArrayList(Answer) = .empty,
    script_pos: usize = 0,
    /// What a key gets once the script has run out.
    default: Answer = .{},
    outbox: std.ArrayList(u8) = .empty,
    connections: u32 = 0,
    /// The user id the client authenticated as, in hex (as it sent it).
    auth_hex: [32]u8 = undefined,
    auth_len: usize = 0,
    hung: bool = false,
    /// The composition last sent and not since committed or cleared, under `mu`.
    composition: [512]u8 = undefined,
    composition_len: usize = 0,

    /// Starts the daemon on a socket of its own.
    pub fn start(alloc: std.mem.Allocator, opts: Options) !*Fake {
        // A start that fails fails the test; what it made is left to the process.
        const self = try alloc.create(Fake);
        self.* = .{ .alloc = alloc, .opts = opts, .listen_fd = -1, .wake_fd = -1 };
        const name = try std.fmt.bufPrint(&self.name, "wgz-ime-fake-{d}-{d}", .{ linux.getpid(), next_name.fetchAdd(1, .monotonic) });
        self.name_len = name.len;
        const fd = linux.socket(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.CLOEXEC, 0);
        if (linux.errno(fd) != .SUCCESS) return error.SocketFailed;
        self.listen_fd = @intCast(fd);
        var sa: linux.sockaddr.un = .{ .path = @splat(0) };
        @memcpy(sa.path[1..][0..name.len], name);
        if (linux.errno(linux.bind(self.listen_fd, @ptrCast(&sa), @intCast(2 + 1 + name.len))) != .SUCCESS) return error.SocketFailed;
        if (linux.errno(linux.listen(self.listen_fd, 4)) != .SUCCESS) return error.SocketFailed;
        const efd = linux.eventfd(0, linux.EFD.CLOEXEC | linux.EFD.NONBLOCK);
        if (linux.errno(efd) != .SUCCESS) return error.SocketFailed;
        self.wake_fd = @intCast(efd);
        self.thread = try std.Thread.spawn(.{}, run, .{self});
        return self;
    }

    /// Stops the thread and frees everything.
    pub fn stop(self: *Fake) void {
        self.stopping.store(true, .release);
        self.poke();
        self.thread.join();
        _ = linux.close(self.listen_fd);
        _ = linux.close(self.wake_fd);
        self.log.deinit(self.alloc);
        self.script.deinit(self.alloc);
        self.outbox.deinit(self.alloc);
        self.alloc.destroy(self);
    }

    /// The bus address to give the client (`unix:abstract=...`), in `buf`.
    pub fn address(self: *const Fake, buf: []u8) []const u8 {
        return std.fmt.bufPrint(buf, "unix:abstract={s}", .{self.name[0..self.name_len]}) catch unreachable;
    }

    fn poke(self: *Fake) void {
        const one: u64 = 1;
        _ = linux.write(self.wake_fd, std.mem.asBytes(&one), 8);
    }

    /// Queues answers for the next keys, one each in order.
    pub fn answer(self: *Fake, answers: []const Answer) !void {
        self.mu.lock();
        defer self.mu.unlock();
        try self.script.appendSlice(self.alloc, answers);
    }

    /// Sets what keys get once the script has run out.
    pub fn setDefault(self: *Fake, a: Answer) void {
        self.mu.lock();
        defer self.mu.unlock();
        self.default = a;
    }

    /// A copy of what the client has done so far.
    pub fn records(self: *Fake, alloc: std.mem.Allocator) ![]Record {
        self.mu.lock();
        defer self.mu.unlock();
        return alloc.dupe(Record, self.log.items);
    }

    /// How many records satisfy `pred`.
    pub fn count(self: *Fake, comptime tag: std.meta.Tag(Record)) usize {
        self.mu.lock();
        defer self.mu.unlock();
        var n: usize = 0;
        for (self.log.items) |r| n += @intFromBool(r == tag);
        return n;
    }

    /// The last record of kind `tag`, when there is one.
    pub fn last(self: *Fake, comptime tag: std.meta.Tag(Record)) ?@FieldType(Record, @tagName(tag)) {
        self.mu.lock();
        defer self.mu.unlock();
        var i = self.log.items.len;
        while (i > 0) {
            i -= 1;
            if (self.log.items[i] == tag) return @field(self.log.items[i], @tagName(tag));
        }
        return null;
    }

    /// The keys received, in order.
    pub fn keys(self: *Fake, alloc: std.mem.Allocator) ![]KeyRec {
        self.mu.lock();
        defer self.mu.unlock();
        var n: usize = 0;
        for (self.log.items) |r| n += @intFromBool(r == .key);
        const out = try alloc.alloc(KeyRec, n);
        n = 0;
        for (self.log.items) |r| if (r == .key) {
            out[n] = r.key;
            n += 1;
        };
        return out;
    }

    /// Sends a commit to the client, as if the user had picked a candidate. It ends the composition.
    pub fn emitCommit(self: *Fake, text: []const u8) !void {
        self.remember("");
        var buf: [dbus.max_message]u8 = undefined;
        const n = try self.commitMessage(&buf, text);
        try self.queue(buf[0..n]);
    }

    /// Sends a composition update to the client: `text` with the caret at byte offset `cursor` (negative for none, which ibus,
    /// whose caret is always somewhere, gets as 0). Empty `text` ends the composition.
    pub fn emitPreedit(self: *Fake, text: []const u8, cursor: i32) !void {
        self.remember(text);
        var buf: [dbus.max_message]u8 = undefined;
        const n = try self.preeditMessage(&buf, text, cursor);
        try self.queue(buf[0..n]);
    }

    /// Sends the client what it has no use for: a method call, and a signal of this interface that it does not know.
    pub fn emitNoise(self: *Fake) !void {
        var buf: [512]u8 = undefined;
        var o: dbus.Builder = .{ .buf = &buf };
        var h = self.signalHeader("Unknown", "");
        h.kind = .method_call;
        try dbus.encode(&o, h, "");
        h.kind = .signal;
        try dbus.encode(&o, h, "");
        try self.queue(o.buf[0..o.len]);
    }

    /// Keeps `text` as the composition in progress (empty: none).
    fn remember(self: *Fake, text: []const u8) void {
        self.mu.lock();
        defer self.mu.unlock();
        self.composition_len = @min(text.len, self.composition.len);
        @memcpy(self.composition[0..self.composition_len], text[0..self.composition_len]);
    }

    /// With `Options.reset_commits`, commits the composition in progress and clears it.
    fn commitComposition(self: *Fake, conn: i32) void {
        if (!self.opts.reset_commits) return;
        var text: [512]u8 = undefined;
        self.mu.lock();
        const n = self.composition_len;
        @memcpy(text[0..n], self.composition[0..n]);
        self.composition_len = 0;
        self.mu.unlock();
        if (n == 0) return;
        var buf: [dbus.max_message]u8 = undefined;
        sendAll(conn, buf[0 .. self.commitMessage(&buf, text[0..n]) catch 0]);
        sendAll(conn, buf[0 .. self.preeditMessage(&buf, "", -1) catch 0]);
    }

    fn queue(self: *Fake, bytes: []const u8) !void {
        self.mu.lock();
        defer self.mu.unlock();
        try self.outbox.appendSlice(self.alloc, bytes);
        self.poke();
    }

    // ------------------------------------------------------------ messages the daemon makes

    const ic_path = "/org/freedesktop/portal/inputcontext/1";

    fn signalHeader(self: *const Fake, member: []const u8, sig: []const u8) dbus.Header {
        return .{
            .kind = .signal,
            .serial = 1,
            .path = if (self.opts.flavor == .fcitx) ic_path else "/org/freedesktop/IBus/InputContext_1",
            .interface = if (self.opts.flavor == .fcitx) "org.fcitx.Fcitx.InputContext1" else "org.freedesktop.IBus.InputContext",
            .member = member,
            .sender = ":1.1",
            .signature = sig,
        };
    }

    fn ibusText(b: *dbus.Builder, text: []const u8) !void {
        try b.signature("(sa{sv}sv)");
        try b.pad(8);
        try b.string("IBusText");
        const a = try b.beginArray(8);
        b.endArray(a);
        try b.string(text);
        try b.signature("(sa{sv}av)");
        try b.pad(8);
        try b.string("IBusAttrList");
        const attachments = try b.beginArray(8);
        b.endArray(attachments);
        const attrs = try b.beginArray(1);
        b.endArray(attrs);
    }

    fn commitMessage(self: *const Fake, out: []u8, text: []const u8) !usize {
        var body_buf: [4096]u8 = undefined;
        var body: dbus.Builder = .{ .buf = &body_buf };
        var sig: []const u8 = "s";
        if (self.opts.flavor == .fcitx) {
            try body.string(text);
        } else {
            try ibusText(&body, text);
            sig = "v";
        }
        var o: dbus.Builder = .{ .buf = out };
        try dbus.encode(&o, self.signalHeader(if (self.opts.flavor == .fcitx) "CommitString" else "CommitText", sig), body.buf[0..body.len]);
        return o.len;
    }

    /// The characters of `text` before byte offset `cursor` (0 when negative).
    fn charsBefore(text: []const u8, cursor: i32) u32 {
        if (cursor <= 0) return 0;
        const end = @min(@as(usize, @intCast(cursor)), text.len);
        var n: u32 = 0;
        var i: usize = 0;
        while (i < end) : (n += 1) i += std.unicode.utf8ByteSequenceLength(text[i]) catch 1;
        return n;
    }

    fn preeditMessage(self: *const Fake, out: []u8, text: []const u8, cursor: i32) !usize {
        var body_buf: [4096]u8 = undefined;
        var body: dbus.Builder = .{ .buf = &body_buf };
        var o: dbus.Builder = .{ .buf = out };
        if (self.opts.flavor == .fcitx) {
            const a = try body.beginArray(8);
            if (text.len > 0) {
                try body.pad(8);
                try body.string(text);
                try body.i32_(0);
            }
            body.endArray(a);
            try body.i32_(cursor);
            try dbus.encode(&o, self.signalHeader("UpdateFormattedPreedit", "a(si)i"), body.buf[0..body.len]);
        } else if (text.len == 0) {
            try dbus.encode(&o, self.signalHeader("HidePreeditText", ""), "");
        } else {
            try ibusText(&body, text);
            try body.u32_(charsBefore(text, cursor)); // ibus counts characters
            try body.boolean(true);
            try body.u32_(0);
            try dbus.encode(&o, self.signalHeader("UpdatePreeditText", "vubu"), body.buf[0..body.len]);
        }
        return o.len;
    }

    // ------------------------------------------------------------ the thread

    fn sendAll(fd: i32, bytes: []const u8) void {
        var off: usize = 0;
        while (off < bytes.len) {
            const rc = linux.sendto(fd, bytes[off..].ptr, bytes.len - off, linux.MSG.NOSIGNAL, null, 0);
            if (linux.errno(rc) != .SUCCESS) return;
            off += rc;
        }
    }

    fn sleepMs(ms: u32) void {
        _ = linux.poll(undefined, 0, @intCast(ms));
    }

    fn record(self: *Fake, r: Record) void {
        self.mu.lock();
        defer self.mu.unlock();
        self.log.append(self.alloc, r) catch {};
    }

    fn run(self: *Fake) void {
        var conn: i32 = -1;
        defer if (conn >= 0) {
            _ = linux.close(conn);
        };
        var rx: [dbus.max_message]u8 = undefined;
        var rx_len: usize = 0;
        var phase: enum { auth, begin, live } = .auth;
        while (!self.stopping.load(.acquire)) {
            var pfds = [_]linux.pollfd{
                .{ .fd = self.listen_fd, .events = linux.POLL.IN },
                .{ .fd = self.wake_fd, .events = linux.POLL.IN },
                .{ .fd = conn, .events = linux.POLL.IN },
            };
            _ = linux.poll(&pfds, if (conn >= 0) 3 else 2, -1);
            if (pfds[1].revents & linux.POLL.IN != 0) {
                var n: u64 = undefined;
                _ = linux.read(self.wake_fd, std.mem.asBytes(&n), 8);
                self.mu.lock();
                if (conn >= 0 and !self.hung) sendAll(conn, self.outbox.items);
                self.outbox.clearRetainingCapacity();
                self.mu.unlock();
            }
            if (pfds[0].revents & linux.POLL.IN != 0) {
                const rc = linux.accept4(self.listen_fd, null, null, linux.SOCK.CLOEXEC);
                if (linux.errno(rc) == .SUCCESS) {
                    if (conn >= 0) _ = linux.close(conn);
                    conn = @intCast(rc);
                    rx_len = 0;
                    phase = .auth;
                    self.hung = false;
                    self.connections += 1;
                }
            }
            if (conn >= 0 and pfds[2].revents & (linux.POLL.IN | linux.POLL.HUP) != 0) {
                const rc = linux.recvfrom(conn, rx[rx_len..].ptr, rx.len - rx_len, 0, null, null);
                if (linux.errno(rc) != .SUCCESS or rc == 0) {
                    _ = linux.close(conn);
                    conn = -1;
                    continue;
                }
                rx_len += rc;
                if (self.opts.silent) {
                    rx_len = 0;
                    continue;
                }
                while (true) {
                    switch (phase) {
                        .auth, .begin => {
                            const i = std.mem.indexOf(u8, rx[0..rx_len], "\r\n") orelse break;
                            if (phase == .auth) {
                                const line = rx[0..i];
                                const prefix = "\x00AUTH EXTERNAL ";
                                if (std.mem.startsWith(u8, line, prefix)) {
                                    const hex = line[prefix.len..];
                                    self.auth_len = @min(hex.len, self.auth_hex.len);
                                    @memcpy(self.auth_hex[0..self.auth_len], hex[0..self.auth_len]);
                                }
                                sendAll(conn, if (self.opts.reject_auth) "REJECTED EXTERNAL\r\n" else "OK 0123456789abcdef0123456789abcdef\r\n");
                                phase = .begin;
                            } else phase = .live;
                            std.mem.copyForwards(u8, rx[0 .. rx_len - i - 2], rx[i + 2 .. rx_len]);
                            rx_len -= i + 2;
                        },
                        .live => {
                            const n = (dbus.frameLen(rx[0..rx_len]) catch null) orelse break;
                            if (n > rx_len) break;
                            if (dbus.parse(rx[0..n])) |m| self.handle(conn, m) else |_| {}
                            std.mem.copyForwards(u8, rx[0 .. rx_len - n], rx[n..rx_len]);
                            rx_len -= n;
                        },
                    }
                }
            }
        }
    }

    fn reply(conn: i32, m: dbus.Message, sig: []const u8, body: []const u8) void {
        if (m.header.flags & dbus.flag_no_reply != 0) return;
        var buf: [4096]u8 = undefined;
        var o: dbus.Builder = .{ .buf = &buf };
        dbus.encode(&o, .{ .kind = .method_return, .serial = 1, .reply_serial = m.header.serial, .signature = sig }, body) catch return;
        sendAll(conn, o.buf[0..o.len]);
    }

    fn errorReply(conn: i32, m: dbus.Message) void {
        var buf: [512]u8 = undefined;
        var o: dbus.Builder = .{ .buf = &buf };
        dbus.encode(&o, .{ .kind = .err, .serial = 1, .reply_serial = m.header.serial, .error_name = "org.freedesktop.DBus.Error.UnknownMethod" }, "") catch return;
        sendAll(conn, o.buf[0..o.len]);
    }

    fn handle(self: *Fake, conn: i32, m: dbus.Message) void {
        if (self.hung) return;
        const member = m.header.member orelse "";
        var body_buf: [256]u8 = undefined;
        var b: dbus.Builder = .{ .buf = &body_buf };
        var r = m.reader();
        if (std.mem.eql(u8, member, "Hello")) {
            b.string(":1.1") catch return;
            return reply(conn, m, "s", b.buf[0..b.len]);
        }
        if (std.mem.eql(u8, member, "AddMatch")) return reply(conn, m, "", "");
        if (std.mem.eql(u8, member, "CreateInputContext")) {
            self.record(.create);
            if (self.opts.fail_create) return errorReply(conn, m);
            if (self.opts.flavor == .fcitx) {
                b.string(ic_path) catch return;
                b.u32_(16) catch return; // ay: sixteen zero bytes
                b.raw(&@as([16]u8, @splat(0))) catch return;
                return reply(conn, m, "oay", b.buf[0..b.len]);
            }
            b.string("/org/freedesktop/IBus/InputContext_1") catch return;
            return reply(conn, m, "o", b.buf[0..b.len]);
        }
        if (std.mem.eql(u8, member, "SetCapability")) {
            self.record(.{ .caps = std.mem.readInt(u64, m.body[0..8], .little) });
            return reply(conn, m, "", "");
        }
        if (std.mem.eql(u8, member, "SetCapabilities")) {
            self.record(.{ .caps = std.mem.readInt(u32, m.body[0..4], .little) });
            return reply(conn, m, "", "");
        }
        if (std.mem.eql(u8, member, "FocusIn")) return self.recordReply(conn, m, .focus_in);
        if (std.mem.eql(u8, member, "FocusOut")) {
            self.commitComposition(conn);
            return self.recordReply(conn, m, .focus_out);
        }
        if (std.mem.eql(u8, member, "Reset")) {
            self.commitComposition(conn);
            return self.recordReply(conn, m, .reset);
        }
        if (std.mem.eql(u8, member, "DestroyIC") or std.mem.eql(u8, member, "Destroy")) return self.recordReply(conn, m, .destroy);
        if (std.mem.eql(u8, member, "SetCursorRect") or std.mem.eql(u8, member, "SetCursorLocation")) {
            var v: [4]i32 = undefined;
            for (&v) |*x| x.* = r.i32_() catch return;
            return self.recordReply(conn, m, .{ .cursor = v });
        }
        if (std.mem.eql(u8, member, "ProcessKeyEvent")) return self.processKey(conn, m);
        errorReply(conn, m);
    }

    fn recordReply(self: *Fake, conn: i32, m: dbus.Message, r: Record) void {
        self.record(r);
        reply(conn, m, "", "");
    }

    fn processKey(self: *Fake, conn: i32, m: dbus.Message) void {
        var r = m.reader();
        const keyval = r.u32_() catch return;
        const keycode = r.u32_() catch return;
        var state = r.u32_() catch return;
        var release = false;
        if (self.opts.flavor == .fcitx) {
            release = r.boolean() catch return;
        } else {
            release = state & (1 << 30) != 0;
            state &= ~@as(u32, 1 << 30);
        }
        self.record(.{ .key = .{ .keyval = keyval, .keycode = keycode, .state = state, .release = release } });
        self.mu.lock();
        // The script is for presses; a release gets the default.
        const a = if (!release and self.script_pos < self.script.items.len) blk: {
            self.script_pos += 1;
            break :blk self.script.items[self.script_pos - 1];
        } else self.default;
        self.mu.unlock();
        if (a.fail) return errorReply(conn, m);
        if (a.hang) {
            self.hung = true;
            return;
        }
        if (a.delay_ms > 0) sleepMs(a.delay_ms);
        var buf: [dbus.max_message]u8 = undefined;
        if (a.preedit) |p| {
            self.remember(p);
            sendAll(conn, buf[0 .. self.preeditMessage(&buf, p, @intCast(a.cursor orelse p.len)) catch 0]);
        }
        if (a.commit.len > 0) {
            if (a.preedit == null) self.remember("");
            sendAll(conn, buf[0 .. self.commitMessage(&buf, a.commit) catch 0]);
        }
        var bb: [8]u8 = undefined;
        var b: dbus.Builder = .{ .buf = &bb };
        b.boolean(a.handled) catch return;
        reply(conn, m, "b", b.buf[0..b.len]);
    }
};
