//! The IME of the X11 windows: fcitx5's `InputContext1` and ibus's `InputContext` over D-Bus (`dbus.zig`), and `Ime`, the
//! per-window state around them (see `docs/design/linux-window.md`, IME). While text input is on and the window has focus each key
//! is offered to the daemon first; the daemon's answer says whether it took the key, and only an unhandled key types through the
//! keymap, in key order. Commits become `text`, composition updates `preedit`. All of it belongs to the window thread.
const std = @import("std");
const input = @import("wgz_input");
const dbus = @import("dbus.zig");
const x11 = @import("x11.zig");

/// How long a daemon may take to answer a key, and to be set up, before it is dropped and the keymap path takes over.
pub const timeout_ms = 1000;

/// The part of the one `timeout_ms` budget for finding and setting up a daemon that fcitx5 may use up before ibus is tried, so
/// that a fcitx5 that hangs still leaves ibus a share (a daemon on this machine answers in milliseconds).
pub const fcitx_budget_ms = 600;

/// How long after a failure (no daemon, or one dropped) before `Ime` tries to connect again.
pub const retry_ms = 5000;

/// Keys the daemon may hold unanswered; one more drops it.
pub const max_pending = 32;

/// How long after a `Reset` the daemon's commits and composition updates are dropped, unless a key is offered first: ibus may
/// commit the composition it is resetting, and an engine may commit in its own reset (Chromium's figure for the same rule).
pub const cancel_discard_ms = 100;

/// Longest composition kept for the focus-loss commit, in UTF-8 bytes (a `Preedit` holds only `input.max_preedit_bytes`), and
/// the most of fcitx5's pieces gathered. A longer composition is cut there, and a character cut in two is not typed. No more
/// characters than the input queue holds.
pub const max_composition_bytes = 1024;

/// Which daemon a client speaks to.
pub const Flavor = enum { fcitx, ibus };

const fcitx_dest = "org.fcitx.Fcitx5";
const fcitx_ic_iface = "org.fcitx.Fcitx.InputContext1";
const ibus_dest = "org.freedesktop.IBus";
const ibus_ic_iface = "org.freedesktop.IBus.InputContext";

/// fcitx5 `CapabilityFlag`: `Preedit` and `FormattedPreedit`.
const fcitx_cap_preedit: u64 = (1 << 1) | (1 << 4);
/// ibus capabilities: `IBUS_CAP_PREEDIT_TEXT`, and `IBUS_CAP_FOCUS` (always).
const ibus_cap_preedit: u32 = 1;
const ibus_cap_focus: u32 = 8;
/// ibus carries a key release as this bit of the state.
const ibus_release_mask: u32 = 1 << 30;

// ---------------------------------------------------------------- finding the daemons

/// What decides where the daemons are, from the process's environment (or a test's).
pub const Env = struct {
    /// `DBUS_SESSION_BUS_ADDRESS`, where fcitx5 is.
    session: ?[]const u8 = null,
    /// `IBUS_ADDRESS`.
    ibus: ?[]const u8 = null,
    /// `XDG_CONFIG_HOME` and `HOME`, which say where ibus's address file is.
    xdg_config: ?[]const u8 = null,
    home: ?[]const u8 = null,
    /// `DISPLAY`, which names ibus's address file.
    display: ?[]const u8 = null,
    /// The machine id that names ibus's address file; null reads it from the first of `machine_id_files` that exists.
    machine_id: ?[]const u8 = null,
    machine_id_files: []const []const u8 = &.{ "/var/lib/dbus/machine-id", "/etc/machine-id" },

    /// The process's environment.
    pub fn fromProcess() Env {
        return .{
            .session = getenv("DBUS_SESSION_BUS_ADDRESS"),
            .ibus = getenv("IBUS_ADDRESS"),
            .xdg_config = getenv("XDG_CONFIG_HOME"),
            .home = getenv("HOME"),
            .display = getenv("DISPLAY"),
        };
    }
};

fn getenv(name: [*:0]const u8) ?[]const u8 {
    const v = std.mem.span(std.c.getenv(name) orelse return null);
    return if (v.len == 0) null else v;
}

/// The name of ibus's address file for a machine and a `DISPLAY` (`<machine id>-<host>-<display number>`, the host `unix` when
/// the display names none).
pub fn ibusFileName(buf: []u8, machine_id: []const u8, display: []const u8) ?[]const u8 {
    const colon = std.mem.lastIndexOfScalar(u8, display, ':') orelse return null;
    const host = if (colon == 0) "unix" else display[0..colon];
    var rest = display[colon + 1 ..];
    if (std.mem.indexOfScalar(u8, rest, '.')) |dot| rest = rest[0..dot];
    return std.fmt.bufPrint(buf, "{s}-{s}-{s}", .{ machine_id, host, rest }) catch null;
}

/// The address in ibus's address file's contents (`IBUS_ADDRESS=...` on one line).
pub fn ibusAddressIn(file: []const u8) ?[]const u8 {
    var lines = std.mem.splitScalar(u8, file, '\n');
    while (lines.next()) |l| {
        const line = std.mem.trim(u8, l, " \r\t");
        if (std.mem.startsWith(u8, line, "IBUS_ADDRESS=")) return line["IBUS_ADDRESS=".len..];
    }
    return null;
}

/// The address of ibus's bus: `IBUS_ADDRESS`, else the file under `~/.config/ibus/bus/`. Owned by the caller.
pub fn findIbus(alloc: std.mem.Allocator, env: Env) std.mem.Allocator.Error!?[]u8 {
    if (env.ibus) |a| return try alloc.dupe(u8, a);
    const display = env.display orelse return null;
    var dir_buf: [512]u8 = undefined;
    const dir = if (env.xdg_config) |c|
        std.fmt.bufPrint(&dir_buf, "{s}/ibus/bus", .{c}) catch return null
    else if (env.home) |h|
        std.fmt.bufPrint(&dir_buf, "{s}/.config/ibus/bus", .{h}) catch return null
    else
        return null;
    var id_owned: ?[]u8 = null;
    defer if (id_owned) |b| alloc.free(b);
    const id = env.machine_id orelse blk: {
        for (env.machine_id_files) |p| {
            if (x11.readFile(alloc, p) catch null) |b| {
                id_owned = b;
                break :blk std.mem.trim(u8, b, " \r\n\t");
            }
        }
        return null;
    };
    var name_buf: [256]u8 = undefined;
    const name = ibusFileName(&name_buf, id, display) orelse return null;
    var path_buf: [800]u8 = undefined;
    const path = std.fmt.bufPrint(&path_buf, "{s}/{s}", .{ dir, name }) catch return null;
    const file = (x11.readFile(alloc, path) catch return null) orelse return null;
    defer alloc.free(file);
    return try alloc.dupe(u8, ibusAddressIn(file) orelse return null);
}

// ---------------------------------------------------------------- a daemon connection

/// What a daemon told us.
pub const Event = union(enum) {
    /// Text to type, UTF-8.
    commit: []const u8,
    /// The composition in progress, UTF-8, with the caret as a byte offset into it; empty text ends it.
    preedit: struct { text: []const u8, cursor: ?u32 },
    /// The answer to a key: `serial` is what `Client.processKey` returned.
    reply: struct { serial: u32, handled: bool },
};

/// Milliseconds from now to `deadline`, 0 once it has passed.
fn remaining(deadline: u64) u32 {
    const now = dbus.nowMs();
    return @intCast(@min(if (deadline > now) deadline - now else 0, std.math.maxInt(u32)));
}

/// A connection to one daemon with one input context.
pub const Client = struct {
    alloc: std.mem.Allocator,
    conn: dbus.Conn,
    flavor: Flavor,
    ic_buf: [128]u8 = undefined,
    ic_len: usize = 0,
    pre: [max_composition_bytes]u8 = undefined,

    fn ic(self: *const Client) []const u8 {
        return self.ic_buf[0..self.ic_len];
    }

    fn dest(self: *const Client) []const u8 {
        return if (self.flavor == .fcitx) fcitx_dest else ibus_dest;
    }

    fn iface(self: *const Client) []const u8 {
        return if (self.flavor == .fcitx) fcitx_ic_iface else ibus_ic_iface;
    }

    /// Connects to fcitx5 on the session bus at `address` and makes an input context; `preedit` declares the preedit
    /// capability (the daemon draws no composition then). All of it ends by `deadline` (`dbus.nowMs()` time).
    pub fn connectFcitx(alloc: std.mem.Allocator, address: []const u8, display: []const u8, preedit: bool, deadline: u64) dbus.Error!*Client {
        const self = try alloc.create(Client);
        errdefer alloc.destroy(self);
        self.* = .{ .alloc = alloc, .conn = try dbus.Conn.open(alloc, address, remaining(deadline)), .flavor = .fcitx };
        errdefer self.conn.deinit();
        var buf: [512]u8 = undefined;
        var b: dbus.Builder = .{ .buf = &buf };
        const props = try b.beginArray(8);
        var disp_buf: [128]u8 = undefined;
        const disp = std.fmt.bufPrint(&disp_buf, "x11:{s}", .{display}) catch "x11:";
        for ([_][2][]const u8{ .{ "program", "wgz" }, .{ "display", disp } }) |kv| {
            try b.pad(8);
            try b.string(kv[0]);
            try b.string(kv[1]);
        }
        b.endArray(props);
        const m = try self.conn.call(.{ .kind = .method_call, .destination = fcitx_dest, .path = "/org/freedesktop/portal/inputmethod", .interface = "org.fcitx.Fcitx.InputMethod1", .member = "CreateInputContext", .signature = "a(ss)" }, b.buf[0..b.len], deadline);
        try self.takeContext(m);
        var cap: [8]u8 = undefined;
        var cb: dbus.Builder = .{ .buf = &cap };
        try cb.u64_(if (preedit) fcitx_cap_preedit else 0);
        _ = try self.callIc("SetCapability", "t", cb.buf[0..cb.len], deadline);
        return self;
    }

    /// Connects to ibus's bus at `address` and makes an input context, all by `deadline` (`dbus.nowMs()` time).
    pub fn connectIbus(alloc: std.mem.Allocator, address: []const u8, preedit: bool, deadline: u64) dbus.Error!*Client {
        const self = try alloc.create(Client);
        errdefer alloc.destroy(self);
        self.* = .{ .alloc = alloc, .conn = try dbus.Conn.open(alloc, address, remaining(deadline)), .flavor = .ibus };
        errdefer self.conn.deinit();
        var buf: [64]u8 = undefined;
        var b: dbus.Builder = .{ .buf = &buf };
        try b.string("wgz");
        const m = try self.conn.call(.{ .kind = .method_call, .destination = ibus_dest, .path = "/org/freedesktop/IBus", .interface = "org.freedesktop.IBus", .member = "CreateInputContext", .signature = "s" }, b.buf[0..b.len], deadline);
        try self.takeContext(m);
        var cap: [8]u8 = undefined;
        var cb: dbus.Builder = .{ .buf = &cap };
        try cb.u32_(ibus_cap_focus | if (preedit) ibus_cap_preedit else 0);
        _ = try self.callIc("SetCapabilities", "u", cb.buf[0..cb.len], deadline);
        return self;
    }

    /// Reads the input context's path from the reply of `CreateInputContext` and asks the bus for its signals.
    fn takeContext(self: *Client, m: dbus.Message) dbus.Error!void {
        if (m.header.kind != .method_return) return error.ProtocolError;
        var r = m.reader();
        const path = try r.string();
        if (path.len > self.ic_buf.len) return error.TooLarge;
        @memcpy(self.ic_buf[0..path.len], path);
        self.ic_len = path.len;
        var buf: [256]u8 = undefined;
        var b: dbus.Builder = .{ .buf = &buf };
        var rule_buf: [200]u8 = undefined;
        const rule = std.fmt.bufPrint(&rule_buf, "type='signal',path='{s}'", .{path}) catch return error.TooLarge;
        try b.string(rule);
        _ = try self.conn.send(.{ .kind = .method_call, .flags = dbus.flag_no_reply, .destination = "org.freedesktop.DBus", .path = "/org/freedesktop/DBus", .interface = "org.freedesktop.DBus", .member = "AddMatch", .signature = "s" }, b.buf[0..b.len], dbus.nowMs() + timeout_ms);
    }

    /// Closes the connection (after telling the daemon the context is done, when `polite`).
    pub fn deinit(self: *Client, polite: bool) void {
        if (polite) _ = self.callIc(if (self.flavor == .fcitx) "DestroyIC" else "Destroy", "", "", dbus.nowMs() + 50) catch {};
        self.conn.deinit();
        self.alloc.destroy(self);
    }

    /// A call on the input context with no reply wanted.
    fn callIc(self: *Client, member: []const u8, sig: []const u8, body: []const u8, deadline: u64) dbus.Error!u32 {
        return self.conn.send(.{ .kind = .method_call, .flags = dbus.flag_no_reply, .destination = self.dest(), .path = self.ic(), .interface = self.iface(), .member = member, .signature = sig }, body, deadline);
    }

    /// Tells the daemon whether the window has the focus.
    pub fn focus(self: *Client, in: bool) dbus.Error!void {
        _ = try self.callIc(if (in) "FocusIn" else "FocusOut", "", "", dbus.nowMs() + timeout_ms);
    }

    /// Asks the daemon to drop the composition in progress (`Reset`).
    pub fn reset(self: *Client) dbus.Error!void {
        _ = try self.callIc("Reset", "", "", dbus.nowMs() + timeout_ms);
    }

    /// Tells the daemon where the caret is, a rectangle in root coordinates.
    pub fn cursorRect(self: *Client, x: i32, y: i32, w: i32, h: i32) dbus.Error!void {
        var buf: [16]u8 = undefined;
        var b: dbus.Builder = .{ .buf = &buf };
        for ([_]i32{ x, y, w, h }) |v| try b.i32_(v);
        _ = try self.callIc(if (self.flavor == .fcitx) "SetCursorRect" else "SetCursorLocation", "iiii", b.buf[0..b.len], dbus.nowMs() + timeout_ms);
    }

    /// Offers a key to the daemon and returns the serial its answer (`Event.reply`) will carry. `keycode` is the X keycode.
    pub fn processKey(self: *Client, keyval: u32, keycode: u8, state: u32, release: bool, time: u32) dbus.Error!u32 {
        var buf: [32]u8 = undefined;
        var b: dbus.Builder = .{ .buf = &buf };
        const h: dbus.Header = .{ .kind = .method_call, .destination = self.dest(), .path = self.ic(), .interface = self.iface(), .member = "ProcessKeyEvent" };
        var hh = h;
        if (self.flavor == .fcitx) {
            try b.u32_(keyval);
            try b.u32_(keycode);
            try b.u32_(state);
            try b.boolean(release);
            try b.u32_(time);
            hh.signature = "uuubu";
        } else {
            try b.u32_(keyval);
            try b.u32_(@as(u32, keycode) -| 8); // ibus takes the evdev code
            try b.u32_(state | if (release) ibus_release_mask else 0);
            hh.signature = "uuu";
        }
        return self.conn.send(hh, b.buf[0..b.len], dbus.nowMs() + timeout_ms);
    }

    /// The next thing the daemon said, or null. The slices are valid until the next call.
    pub fn nextEvent(self: *Client) dbus.Error!?Event {
        while (try self.conn.next()) |m| {
            if (self.decode(m)) |ev| return ev;
        }
        return null;
    }

    fn decode(self: *Client, m: dbus.Message) ?Event {
        switch (m.header.kind) {
            .method_return, .err => {
                const serial = m.header.reply_serial orelse return null;
                if (m.header.kind == .err) return .{ .reply = .{ .serial = serial, .handled = false } };
                if (!std.mem.eql(u8, m.header.signature, "b")) return null;
                var r = m.reader();
                return .{ .reply = .{ .serial = serial, .handled = r.boolean() catch return null } };
            },
            .signal => return self.decodeSignal(m) catch null,
            .method_call => return null,
        }
    }

    fn decodeSignal(self: *Client, m: dbus.Message) dbus.Error!?Event {
        var r = m.reader();
        if (self.flavor == .fcitx) {
            if (m.isSignal(fcitx_ic_iface, "CommitString")) return .{ .commit = try r.string() };
            if (!m.isSignal(fcitx_ic_iface, "UpdateFormattedPreedit")) return null;
            // a(si) i: the formatted pieces, then the caret as a byte offset (-1 for none).
            const n = try r.beginArray(8);
            const end = r.pos + n;
            var len: usize = 0;
            while (r.pos < end) {
                try r.pad(8);
                const s = try r.string();
                _ = try r.i32_();
                const k = @min(s.len, self.pre.len - len);
                @memcpy(self.pre[len..][0..k], s[0..k]);
                len += k;
            }
            const cursor = try r.i32_();
            return .{ .preedit = .{ .text = self.pre[0..len], .cursor = if (cursor >= 0) @intCast(cursor) else null } };
        }
        if (m.isSignal(ibus_ic_iface, "CommitText")) return .{ .commit = try ibusText(&r) };
        if (m.isSignal(ibus_ic_iface, "HidePreeditText")) return .{ .preedit = .{ .text = "", .cursor = null } };
        if (!m.isSignal(ibus_ic_iface, "UpdatePreeditText")) return null;
        // v u b u: the text, the caret in characters, whether to show it, the focus mode.
        const text = try ibusText(&r);
        const cursor_chars = try r.u32_();
        if (!try r.boolean()) return .{ .preedit = .{ .text = "", .cursor = null } };
        var bytes: usize = 0;
        var chars: u32 = 0;
        while (chars < cursor_chars and bytes < text.len) : (chars += 1) {
            bytes += std.unicode.utf8ByteSequenceLength(text[bytes]) catch 1;
        }
        return .{ .preedit = .{ .text = text, .cursor = @intCast(@min(bytes, text.len)) } };
    }
};

/// The text of an `IBusText` variant: `v` holding `(sa{sv}sv)`, "IBusText", attachments, the text, the attributes.
fn ibusText(r: *dbus.Reader) dbus.Error![]const u8 {
    const sig = try r.signature();
    if (!std.mem.eql(u8, sig, "(sa{sv}sv)")) return error.ProtocolError;
    try r.pad(8);
    _ = try r.string();
    _ = try r.skip("a{sv}");
    const text = try r.string();
    _ = try r.skip("v");
    return text;
}

// ---------------------------------------------------------------- the window's IME

/// What the window wants of the IME at this moment.
pub const Want = struct {
    /// Text input is on and the window has the focus.
    focus: bool,
    /// Text input is on: when `focus` is false, it says whether the window lost the focus (on) or text input went off.
    text_on: bool = true,
    /// Changes with each `cancelComposition()` call; a change seen while `focus` holds cancels the composition.
    cancel_gen: u32 = 0,
    /// Changes whenever `caret` was set, so the same rectangle set again is still noticed after the window moved.
    caret_gen: u32,
    /// The caret in physical pixels from the window's origin.
    caret: input.Rect,
};

const Pending = struct {
    serial: u32,
    keycode: u8,
    state: u16,
    status: enum { pending, handled, unhandled } = .pending,
    sent_ms: u64,
};

/// The window's IME: the connection (made when first needed), what the daemon has been told, and the keys it has not answered.
/// `ctx` (the window) takes what comes out: `imeText(cp)`, `imePreedit(Preedit)`, `imeKeyText(keycode, state)` for a key the
/// daemon did not handle (type it through the keymap), and `imeOrigin()` for where the window's origin is on the root.
pub const Ime = struct {
    alloc: std.mem.Allocator,
    /// `ChildOptions.preedit`: declare the preedit capability and report the composition.
    want_preedit: bool = false,
    client: ?*Client = null,
    /// The daemon knows the window has the focus.
    focused: bool = false,
    caret_sent: ?[4]i32 = null,
    caret_gen: u32 = 0,
    /// The window may have moved, so the caret's place on the root must be looked up again.
    origin_stale: bool = true,
    preedit_showing: bool = false,
    /// The daemon's composition while one shows, unclipped up to `max_composition_bytes`: what focus loss commits on a
    /// preedit window.
    composition: [max_composition_bytes]u8 = undefined,
    composition_len: usize = 0,
    /// The `Want.cancel_gen` last seen.
    cancel_seen: u32 = 0,
    /// After a `Reset`, the daemon's commits and composition updates are dropped until this time (`dbus.nowMs()`), or until a
    /// key is offered; 0 when not dropping.
    discard_until: u64 = 0,
    retry_at: u64 = 0,
    pending: [max_pending]Pending = undefined,
    head: usize = 0,
    len: usize = 0,

    /// The socket to wait on, or -1.
    pub fn fd(self: *const Ime) i32 {
        return if (self.client) |c| c.conn.fd else -1;
    }

    /// Milliseconds until the daemon is due to have answered the oldest key, null when no key waits.
    pub fn timeoutMs(self: *const Ime) ?u32 {
        if (self.len == 0) return null;
        const due = self.pending[self.head].sent_ms + timeout_ms;
        const now = dbus.nowMs();
        return @intCast(if (due > now) due - now else 0);
    }

    /// Marks the window as possibly moved.
    pub fn moved(self: *Ime) void {
        self.origin_stale = true;
    }

    /// Whether the daemon's commits and composition updates are being dropped after a `Reset`.
    pub fn discarding(self: *const Ime) bool {
        return self.discard_until != 0 and dbus.nowMs() < self.discard_until;
    }

    /// Brings the daemon in line with `want`: connects when focus is wanted, sends focus in and out, and the caret rectangle
    /// when it changed, and cancels the composition when `want.cancel_gen` moved. Ending the focus first delivers what the
    /// daemon has already sent, as still focused; then it resets the composition, discarding it, when text input went off;
    /// when the window lost the focus, a preedit window commits the composition it showed (an empty `preedit`, then its
    /// text) and then resets the daemon's, and a window without preedit leaves it to the daemon.
    pub fn sync(self: *Ime, ctx: anytype, want: Want) void {
        const cancel = want.cancel_gen != self.cancel_seen;
        self.cancel_seen = want.cancel_gen; // a cancel made while there is no focus is nothing, then or later
        if (!want.focus) {
            // What the daemon sent before the focus went is still this window's, and comes first.
            if (self.focused) self.service(ctx);
            if (self.focused) {
                self.focused = false;
                self.caret_sent = null;
                if (self.client) |c| self.endFocus(ctx, c, want.text_on);
            }
            self.clearPreedit(ctx);
            return;
        }
        if (self.client == null) {
            if (dbus.nowMs() < self.retry_at) return;
            self.connect();
        }
        const c = self.client orelse return;
        if (!self.focused) {
            c.focus(true) catch return self.drop(ctx);
            self.focused = true;
            self.caret_sent = null;
        }
        if (cancel) self.reset(ctx, c) catch return self.drop(ctx);
        if (self.caret_sent == null or self.caret_gen != want.caret_gen or self.origin_stale) {
            const origin = ctx.imeOrigin() orelse return;
            const rect: [4]i32 = .{
                origin[0] + roundI32(want.caret.x),
                origin[1] + roundI32(want.caret.y),
                roundI32(want.caret.width),
                roundI32(want.caret.height),
            };
            self.caret_gen = want.caret_gen;
            self.origin_stale = false;
            if (self.caret_sent == null or !std.mem.eql(i32, &self.caret_sent.?, &rect)) {
                c.cursorRect(rect[0], rect[1], rect[2], rect[3]) catch return self.drop(ctx);
                self.caret_sent = rect;
            }
        }
    }

    /// The focus the daemon knows of ends: text input went off (`text_on` false), or the window lost the focus.
    fn endFocus(self: *Ime, ctx: anytype, c: *Client, text_on: bool) void {
        if (!text_on) {
            self.reset(ctx, c) catch return self.drop(ctx);
        } else if (self.want_preedit and self.preedit_showing) {
            self.clearPreedit(ctx);
            self.typeUtf8(ctx, self.composition[0..self.composition_len]);
            self.reset(ctx, c) catch return self.drop(ctx);
            // `reset` saw no composition showing, but there was one: the daemon's own commit of it is dropped, even when the
            // focus is back before that commit is read.
            self.discard_until = dbus.nowMs() + cancel_discard_ms;
        }
        c.focus(false) catch self.drop(ctx);
    }

    /// Resets the daemon's composition and clears the one showing, dropping what the daemon says about it for a while when a
    /// composition can exist: one is showing, a key is unanswered, or the window has no preedit capability and cannot tell.
    /// Otherwise nothing is dropped, so text committed unasked (an on-screen keyboard) is not lost.
    fn reset(self: *Ime, ctx: anytype, c: *Client) dbus.Error!void {
        try c.reset();
        if (self.preedit_showing or self.len > 0 or !self.want_preedit) self.discard_until = dbus.nowMs() + cancel_discard_ms;
        self.clearPreedit(ctx);
    }

    fn connect(self: *Ime) void {
        const start = dbus.nowMs();
        self.retry_at = start + retry_ms;
        const total = start + timeout_ms; // finding and setting up, fcitx5 and ibus together
        const env = Env.fromProcess();
        const display = env.display orelse "";
        if (env.session) |s| {
            if (Client.connectFcitx(self.alloc, s, display, self.want_preedit, start + fcitx_budget_ms)) |c| {
                self.client = c;
                return;
            } else |_| {}
        }
        const addr = (findIbus(self.alloc, env) catch null) orelse return;
        defer self.alloc.free(addr);
        self.client = Client.connectIbus(self.alloc, addr, self.want_preedit, total) catch null;
    }

    /// Offers a key to the daemon. True when the daemon has it (or, for a release, there is nothing more to do): a press then
    /// waits for the answer, and `imeKeyText` types it if the daemon did not take it. False when there is no daemon, and the
    /// window types the key through the keymap at once.
    pub fn offerKey(self: *Ime, ctx: anytype, keyval: u32, keycode: u8, state: u16, press: bool, time: u32) bool {
        if (press and self.discard_until != 0) {
            // What the daemon sent before this key is about the composition that was reset: read it while still dropping.
            self.service(ctx);
            self.discard_until = 0;
        }
        const c = self.client orelse return false;
        if (!self.focused) return false;
        if (press and self.len == max_pending) {
            self.drop(ctx);
            return false;
        }
        const serial = c.processKey(keyval, keycode, state, !press, time) catch {
            self.drop(ctx);
            return false;
        };
        if (press) {
            self.pending[(self.head + self.len) % max_pending] = .{ .serial = serial, .keycode = keycode, .state = state, .sent_ms = dbus.nowMs() };
            self.len += 1;
        }
        return true;
    }

    /// Reads what the daemon said and delivers it, and drops a daemon that has not answered a key in time.
    pub fn service(self: *Ime, ctx: anytype) void {
        const c = self.client orelse return;
        c.conn.readAvailable() catch return self.drop(ctx);
        while (c.nextEvent() catch return self.drop(ctx)) |ev| switch (ev) {
            // A preedit window commits its own composition when it loses the focus, so the daemon's later commit is dropped.
            .commit => |s| if (!self.discarding() and (self.focused or !self.want_preedit)) self.commit(ctx, s),
            .preedit => |p| if (self.want_preedit and self.focused and !self.discarding()) {
                const pre = input.Preedit.fromUtf8(p.text, if (p.cursor) |k| .{ .start = @intCast(@min(k, std.math.maxInt(u16))), .end = @intCast(@min(k, std.math.maxInt(u16))) } else null);
                ctx.imePreedit(pre);
                self.preedit_showing = p.text.len > 0;
                self.composition_len = @min(p.text.len, max_composition_bytes);
                @memcpy(self.composition[0..self.composition_len], p.text[0..self.composition_len]);
            },
            .reply => |r| {
                for (0..self.len) |i| {
                    const e = &self.pending[(self.head + i) % max_pending];
                    if (e.serial == r.serial) e.status = if (r.handled) .handled else .unhandled;
                }
                self.flush(ctx);
            },
        };
        if (self.timeoutMs()) |t| if (t == 0) self.drop(ctx);
    }

    fn commit(self: *Ime, ctx: anytype, s: []const u8) void {
        self.clearPreedit(ctx);
        self.typeUtf8(ctx, s);
    }

    /// `s` as `text` codepoints.
    fn typeUtf8(_: *Ime, ctx: anytype, s: []const u8) void {
        var i: usize = 0;
        while (i < s.len) {
            // What is not UTF-8 is skipped a byte at a time.
            const w = std.unicode.utf8ByteSequenceLength(s[i]) catch 1;
            if (i + w <= s.len and std.unicode.utf8ValidateSlice(s[i..][0..w])) {
                ctx.imeText(std.unicode.utf8Decode(s[i..][0..w]) catch unreachable);
                i += w;
            } else i += 1;
        }
    }

    fn clearPreedit(self: *Ime, ctx: anytype) void {
        if (!self.preedit_showing) return;
        self.preedit_showing = false;
        ctx.imePreedit(.{});
    }

    /// Releases the text of the keys at the front that have been answered.
    fn flush(self: *Ime, ctx: anytype) void {
        while (self.len > 0 and self.pending[self.head].status != .pending) {
            const e = self.pending[self.head];
            self.head = (self.head + 1) % max_pending;
            self.len -= 1;
            if (e.status == .unhandled) ctx.imeKeyText(e.keycode, e.state);
        }
    }

    /// Gives up on the daemon: the keys waiting are typed through the keymap, in order, and typing goes on without it.
    fn drop(self: *Ime, ctx: anytype) void {
        for (0..self.len) |i| {
            const e = &self.pending[(self.head + i) % max_pending];
            if (e.status == .pending) e.status = .unhandled;
        }
        self.flush(ctx);
        self.clearPreedit(ctx);
        if (self.client) |c| c.deinit(false);
        self.client = null;
        self.focused = false;
        self.caret_sent = null;
        self.retry_at = dbus.nowMs() + retry_ms;
    }

    /// Closes the connection, telling the daemon the context is gone.
    pub fn deinit(self: *Ime) void {
        if (self.client) |c| {
            if (self.focused) c.focus(false) catch {};
            c.deinit(true);
        }
        self.client = null;
    }
};

fn roundI32(v: f32) i32 {
    return @intFromFloat(std.math.clamp(@round(v), -1e9, 1e9));
}
