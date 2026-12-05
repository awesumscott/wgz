//! The X11 wire protocol client: display names, unix, abstract and TCP sockets, `MIT-MAGIC-COOKIE-1` from the authority file,
//! the connection handshake, resource ids, request and reply sequencing, events and errors as values (see
//! `docs/design/linux-window.md`). No libxcb, Xlib or other C library: the protocol subset is written here, in the byte order
//! the client asks the server for (little-endian), so every encoder and decoder is a pure function over bytes and is tested
//! without a server. A `Conn` is not thread-safe: the window thread owns it.
//!
//! Sockets are non-blocking and every wait is a `poll` with the connection's timeout, so a server that hangs is an
//! `error.Timeout` and one that closes the socket is `error.ConnectionClosed`, never a hang.
const std = @import("std");
const linux = std.os.linux;
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;

/// Everything a connection can fail with.
pub const Error = error{
    /// The display name is empty, unset or malformed.
    BadDisplay,
    /// No socket of the display accepted a connection.
    ConnectFailed,
    /// The server refused the connection (a missing or wrong authorisation cookie).
    AuthFailed,
    /// The server closed the socket.
    ConnectionClosed,
    /// The server did not answer within `Options.timeout_ms`.
    Timeout,
    /// The server sent something that is not X11, or a screen the display does not have.
    ProtocolError,
    /// The server answered a request with an error packet; the details are in `Conn.last_error`.
    RequestFailed,
    /// A request would exceed the 4 * 65535 bytes of the core protocol.
    RequestTooLong,
    /// The connection's resource ids are used up.
    OutOfIds,
    OutOfMemory,
};

/// Predefined atoms (X11 protocol, appendix B) the window code uses.
pub const atom = struct {
    pub const ATOM: u32 = 4;
    pub const CARDINAL: u32 = 6;
    pub const RESOURCE_MANAGER: u32 = 23;
    pub const STRING: u32 = 31;
    pub const WM_CLIENT_MACHINE: u32 = 36;
    pub const WM_NAME: u32 = 39;
    pub const WM_CLASS: u32 = 67;
};

/// Event mask bits (`CreateWindow` and `ChangeWindowAttributes` `event_mask`, `SendEvent`).
pub const mask = struct {
    pub const key_press: u32 = 0x1;
    pub const key_release: u32 = 0x2;
    pub const exposure: u32 = 0x8000;
    pub const structure_notify: u32 = 0x20000;
    pub const substructure_notify: u32 = 0x80000;
    pub const substructure_redirect: u32 = 0x100000;
    pub const focus_change: u32 = 0x200000;
    pub const property_change: u32 = 0x400000;
};

// ---------------------------------------------------------------- display names

/// A parsed display name `[host]:number[.screen]`.
pub const Display = struct {
    /// Empty or `unix` for the local sockets, else a TCP host name or address.
    host: []const u8,
    number: u16,
    screen: u16,
    /// A `tcp/` or `inet/` prefix: TCP even for an empty host.
    tcp: bool,
};

/// Parses a display name. The host is everything before the last colon; `tcp/host` and `inet/host` force TCP; an IPv6
/// address may be bracketed. A name with a doubled colon (DECnet) is refused.
pub fn parseDisplay(s: []const u8) error{BadDisplay}!Display {
    const colon = std.mem.lastIndexOfScalar(u8, s, ':') orelse return error.BadDisplay;
    var host = s[0..colon];
    const rest = s[colon + 1 ..];
    if (host.len > 0 and host[host.len - 1] == ':') return error.BadDisplay;
    var tcp = false;
    for ([_][]const u8{ "tcp/", "inet/" }) |prefix| {
        if (std.mem.startsWith(u8, host, prefix)) {
            host = host[prefix.len..];
            tcp = true;
        }
    }
    if (host.len >= 2 and host[0] == '[' and host[host.len - 1] == ']') host = host[1 .. host.len - 1];
    const dot = std.mem.indexOfScalar(u8, rest, '.');
    const number = std.fmt.parseInt(u16, rest[0 .. dot orelse rest.len], 10) catch return error.BadDisplay;
    const screen = if (dot) |d| std.fmt.parseInt(u16, rest[d + 1 ..], 10) catch return error.BadDisplay else 0;
    return .{ .host = host, .number = number, .screen = screen, .tcp = tcp };
}

/// Where to connect.
pub const Address = union(enum) {
    /// A unix socket path.
    unix: []const u8,
    /// A Linux abstract socket, the name without its leading NUL.
    abstract: []const u8,
    tcp: struct { host: []const u8, port: u16 },
};

/// The path of the unix socket of display `number`.
pub fn unixPath(buf: *[32]u8, number: u16) []const u8 {
    return std.fmt.bufPrint(buf, "/tmp/.X11-unix/X{d}", .{number}) catch unreachable;
}

// ---------------------------------------------------------------- authority file

/// `Xauthority` address families.
pub const family = struct {
    pub const internet: u16 = 0;
    pub const internet6: u16 = 6;
    pub const localhost: u16 = 252;
    pub const local: u16 = 256;
    pub const wild: u16 = 65535;
};

/// One record of an authority file.
pub const AuthEntry = struct {
    family: u16,
    address: []const u8,
    number: []const u8,
    name: []const u8,
    data: []const u8,
};

/// Iterates the records of an authority file's bytes (big-endian fields, as `libXau` writes them). A truncated record ends it.
pub const AuthIterator = struct {
    bytes: []const u8,
    pos: usize = 0,

    /// The next record, or null at the end of the file or at a truncated record.
    pub fn next(self: *AuthIterator) ?AuthEntry {
        var p = self.pos;
        const b = self.bytes;
        if (b.len - p < 2) return null;
        const fam = std.mem.readInt(u16, b[p..][0..2], .big);
        p += 2;
        var fields: [4][]const u8 = undefined;
        for (&fields) |*f| {
            if (b.len - p < 2) return null;
            const n = std.mem.readInt(u16, b[p..][0..2], .big);
            p += 2;
            if (b.len - p < n) return null;
            f.* = b[p..][0..n];
            p += n;
        }
        self.pos = p;
        return .{ .family = fam, .address = fields[0], .number = fields[1], .name = fields[2], .data = fields[3] };
    }
};

/// What a connection reached, for matching authority entries.
pub const AuthTarget = struct {
    number: u16,
    /// True for the local sockets and the loopback: entries of family `local` match by this machine's host name.
    local: bool,
    hostname: []const u8,
    /// The peer address of a non-loopback TCP connection (4 or 16 bytes), else empty.
    peer: []const u8 = &.{},
};

/// The cookie of the first `MIT-MAGIC-COOKIE-1` record of `file` that names `t`: the display number (or none), and the family
/// `wild`, or `local` (by host name) or `localhost` for a local connection, or `internet`/`internet6` with the peer's address.
pub fn findCookie(file: []const u8, t: AuthTarget) ?[]const u8 {
    var it: AuthIterator = .{ .bytes = file };
    var num_buf: [8]u8 = undefined;
    const num = std.fmt.bufPrint(&num_buf, "{d}", .{t.number}) catch unreachable;
    while (it.next()) |e| {
        if (!std.mem.eql(u8, e.name, "MIT-MAGIC-COOKIE-1")) continue;
        if (e.number.len != 0 and !std.mem.eql(u8, e.number, num)) continue;
        const ok = switch (e.family) {
            family.wild => true,
            family.local => t.local and std.mem.eql(u8, e.address, t.hostname),
            family.localhost => t.local,
            family.internet => !t.local and t.peer.len == 4 and std.mem.eql(u8, e.address, t.peer),
            family.internet6 => !t.local and t.peer.len == 16 and std.mem.eql(u8, e.address, t.peer),
            else => false,
        };
        if (ok) return e.data;
    }
    return null;
}

/// Writes one authority record in file format.
pub fn writeAuthEntry(w: *Writer, e: AuthEntry) Writer.Error!void {
    try w.writeInt(u16, e.family, .big);
    for ([_][]const u8{ e.address, e.number, e.name, e.data }) |f| {
        try w.writeInt(u16, @intCast(f.len), .big);
        try w.writeAll(f);
    }
}

// ---------------------------------------------------------------- request encoders

/// Why an encoder failed: its writer is full, or the request does not fit the core protocol's 16-bit length.
pub const EncodeError = Writer.Error || error{RequestTooLong};

fn pad4(n: usize) usize {
    return (4 - (n & 3)) & 3;
}

fn header(w: *Writer, opcode: u8, data: u8, words: usize) EncodeError!void {
    if (words > 0xFFFF) return error.RequestTooLong;
    try w.writeByte(opcode);
    try w.writeByte(data);
    try w.writeInt(u16, @intCast(words), .little);
}

fn writePad(w: *Writer, n: usize) Writer.Error!void {
    try w.splatByteAll(0, pad4(n));
}

/// Window attributes `CreateWindow` and `ChangeWindowAttributes` take; null leaves one unset.
pub const WindowAttrs = struct {
    /// 0 is `None`: the server never paints the window, as a window a GPU presents to wants.
    background_pixmap: ?u32 = null,
    background_pixel: ?u32 = null,
    override_redirect: ?bool = null,
    event_mask: ?u32 = null,

    fn valueMask(self: WindowAttrs) u32 {
        var m: u32 = 0;
        if (self.background_pixmap != null) m |= 0x1;
        if (self.background_pixel != null) m |= 0x2;
        if (self.override_redirect != null) m |= 0x200;
        if (self.event_mask != null) m |= 0x800;
        return m;
    }

    fn write(self: WindowAttrs, w: *Writer) Writer.Error!void {
        if (self.background_pixmap) |v| try w.writeInt(u32, v, .little);
        if (self.background_pixel) |v| try w.writeInt(u32, v, .little);
        if (self.override_redirect) |v| try w.writeInt(u32, @intFromBool(v), .little);
        if (self.event_mask) |v| try w.writeInt(u32, v, .little);
    }
};

/// `CreateWindow` arguments; zero `depth` and `visual` copy the parent's.
pub const CreateWindowArgs = struct {
    id: u32,
    parent: u32,
    x: i16 = 0,
    y: i16 = 0,
    width: u16,
    height: u16,
    depth: u8 = 0,
    visual: u32 = 0,
    attrs: WindowAttrs = .{},
};

/// `ConfigureWindow` fields; null leaves one unchanged.
pub const Configure = struct {
    x: ?i32 = null,
    y: ?i32 = null,
    width: ?u32 = null,
    height: ?u32 = null,
};

/// How `ChangeProperty` combines the new data with the old.
pub const PropertyMode = enum(u8) { replace, prepend, append };

/// The core request encoders, each appending one request to a writer.
pub const req = struct {
    /// `CreateWindow` for an `InputOutput` window with no border.
    pub fn createWindow(w: *Writer, a: CreateWindowArgs) EncodeError!void {
        try header(w, 1, a.depth, 8 + @popCount(a.attrs.valueMask()));
        try w.writeInt(u32, a.id, .little);
        try w.writeInt(u32, a.parent, .little);
        try w.writeInt(i16, a.x, .little);
        try w.writeInt(i16, a.y, .little);
        try w.writeInt(u16, a.width, .little);
        try w.writeInt(u16, a.height, .little);
        try w.writeInt(u16, 0, .little); // border width
        try w.writeInt(u16, 1, .little); // InputOutput
        try w.writeInt(u32, a.visual, .little);
        try w.writeInt(u32, a.attrs.valueMask(), .little);
        try a.attrs.write(w);
    }

    /// `ChangeWindowAttributes`.
    pub fn changeWindowAttributes(w: *Writer, window: u32, attrs: WindowAttrs) EncodeError!void {
        try header(w, 2, 0, 3 + @popCount(attrs.valueMask()));
        try w.writeInt(u32, window, .little);
        try w.writeInt(u32, attrs.valueMask(), .little);
        try attrs.write(w);
    }

    fn windowRequest(w: *Writer, opcode: u8, window: u32) EncodeError!void {
        try header(w, opcode, 0, 2);
        try w.writeInt(u32, window, .little);
    }

    /// `DestroyWindow`.
    pub fn destroyWindow(w: *Writer, window: u32) EncodeError!void {
        return windowRequest(w, 4, window);
    }

    /// `MapWindow`.
    pub fn mapWindow(w: *Writer, window: u32) EncodeError!void {
        return windowRequest(w, 8, window);
    }

    /// `UnmapWindow`.
    pub fn unmapWindow(w: *Writer, window: u32) EncodeError!void {
        return windowRequest(w, 10, window);
    }

    /// `TranslateCoordinates` of the point (`x`, `y`) of `src` into `dst`.
    pub fn translateCoordinates(w: *Writer, src: u32, dst: u32, x: i16, y: i16) EncodeError!void {
        try header(w, 40, 0, 4);
        try w.writeInt(u32, src, .little);
        try w.writeInt(u32, dst, .little);
        try w.writeInt(i16, x, .little);
        try w.writeInt(i16, y, .little);
    }

    /// `GetGeometry`.
    pub fn getGeometry(w: *Writer, drawable: u32) EncodeError!void {
        return windowRequest(w, 14, drawable);
    }

    /// `ConfigureWindow`.
    pub fn configureWindow(w: *Writer, window: u32, c: Configure) EncodeError!void {
        var m: u16 = 0;
        if (c.x != null) m |= 0x1;
        if (c.y != null) m |= 0x2;
        if (c.width != null) m |= 0x4;
        if (c.height != null) m |= 0x8;
        try header(w, 12, 0, 3 + @popCount(m));
        try w.writeInt(u32, window, .little);
        try w.writeInt(u16, m, .little);
        try w.writeInt(u16, 0, .little);
        if (c.x) |v| try w.writeInt(i32, v, .little);
        if (c.y) |v| try w.writeInt(i32, v, .little);
        if (c.width) |v| try w.writeInt(u32, v, .little);
        if (c.height) |v| try w.writeInt(u32, v, .little);
    }

    /// `InternAtom`.
    pub fn internAtom(w: *Writer, name: []const u8, only_if_exists: bool) EncodeError!void {
        if (name.len > 0xFFFF) return error.RequestTooLong;
        try header(w, 16, @intFromBool(only_if_exists), 2 + (name.len + pad4(name.len)) / 4);
        try w.writeInt(u16, @intCast(name.len), .little);
        try w.writeInt(u16, 0, .little);
        try w.writeAll(name);
        try writePad(w, name.len);
    }

    /// `ChangeProperty`; `data` is `format / 8` bytes per unit, little-endian.
    pub fn changeProperty(w: *Writer, window: u32, property: u32, ty: u32, format: u8, mode: PropertyMode, data: []const u8) EncodeError!void {
        try header(w, 18, @backingInt(mode), 6 + (data.len + pad4(data.len)) / 4);
        try w.writeInt(u32, window, .little);
        try w.writeInt(u32, property, .little);
        try w.writeInt(u32, ty, .little);
        try w.writeByte(format);
        try w.splatByteAll(0, 3);
        try w.writeInt(u32, @intCast(data.len / (format / 8)), .little);
        try w.writeAll(data);
        try writePad(w, data.len);
    }

    /// `GetProperty` (any type) of `length` 4-byte units from `offset`.
    pub fn getProperty(w: *Writer, window: u32, property: u32, offset: u32, length: u32) EncodeError!void {
        try header(w, 20, 0, 6);
        try w.writeInt(u32, window, .little);
        try w.writeInt(u32, property, .little);
        try w.writeInt(u32, 0, .little); // AnyPropertyType
        try w.writeInt(u32, offset, .little);
        try w.writeInt(u32, length, .little);
    }

    /// `SendEvent`; `event` is the 32 bytes of the event.
    pub fn sendEvent(w: *Writer, destination: u32, propagate: bool, event_mask: u32, event: *const [32]u8) EncodeError!void {
        try header(w, 25, @intFromBool(propagate), 11);
        try w.writeInt(u32, destination, .little);
        try w.writeInt(u32, event_mask, .little);
        try w.writeAll(event);
    }

    /// `SetInputFocus` with `CurrentTime`; `revert_to` is 0 `None`, 1 `PointerRoot` or 2 `Parent`.
    pub fn setInputFocus(w: *Writer, focus: u32, revert_to: u8) EncodeError!void {
        try header(w, 42, revert_to, 3);
        try w.writeInt(u32, focus, .little);
        try w.writeInt(u32, 0, .little);
    }

    /// `GetImage` of a rectangle of `drawable` in `ZPixmap` format, every plane.
    pub fn getImage(w: *Writer, drawable: u32, x: i16, y: i16, width: u16, height: u16) EncodeError!void {
        try header(w, 73, 2, 5);
        try w.writeInt(u32, drawable, .little);
        try w.writeInt(i16, x, .little);
        try w.writeInt(i16, y, .little);
        try w.writeInt(u16, width, .little);
        try w.writeInt(u16, height, .little);
        try w.writeInt(u32, 0xFFFF_FFFF, .little);
    }

    /// `QueryExtension`.
    pub fn queryExtension(w: *Writer, name: []const u8) EncodeError!void {
        if (name.len > 0xFFFF) return error.RequestTooLong;
        try header(w, 98, 0, 2 + (name.len + pad4(name.len)) / 4);
        try w.writeInt(u16, @intCast(name.len), .little);
        try w.writeInt(u16, 0, .little);
        try w.writeAll(name);
        try writePad(w, name.len);
    }

    /// `GetInputFocus`, the cheapest request with a reply, which `Conn.sync` uses as a round trip.
    pub fn getInputFocus(w: *Writer) EncodeError!void {
        try header(w, 43, 0, 1);
    }
};

/// The bytes of a `ClientMessage` event with 32-bit data.
pub fn clientMessageEvent(window: u32, ty: u32, data: [5]u32) [32]u8 {
    var e: [32]u8 = @splat(0);
    e[0] = 33;
    e[1] = 32;
    std.mem.writeInt(u32, e[4..8], window, .little);
    std.mem.writeInt(u32, e[8..12], ty, .little);
    for (data, 0..) |d, i| std.mem.writeInt(u32, e[12 + i * 4 ..][0..4], d, .little);
    return e;
}

/// The bytes of an `Expose` event.
pub fn exposeEvent(window: u32, x: u16, y: u16, width: u16, height: u16, count: u16) [32]u8 {
    var e: [32]u8 = @splat(0);
    e[0] = 12;
    std.mem.writeInt(u32, e[4..8], window, .little);
    inline for (.{ x, y, width, height, count }, 0..) |v, i| std.mem.writeInt(u16, e[8 + i * 2 ..][0..2], v, .little);
    return e;
}

// ---------------------------------------------------------------- decoders

/// An error packet.
pub const XError = struct {
    /// `BadRequest` 1, `BadValue` 2, `BadWindow` 3 and so on (protocol, section 4).
    code: u8,
    /// Low 16 bits of the sequence number of the failed request.
    seq: u16,
    /// The offending resource id or value.
    resource: u32,
    minor: u16,
    major: u8,
};

/// A decoded event; kinds the client does not use are `other` with their code.
pub const Event = union(enum) {
    /// A key went down or up: the keycode is the evdev code plus 8; `state` is the modifier and button state from before it.
    key: struct { window: u32, keycode: u8, press: bool, time: u32, state: u16 },
    /// `FocusIn` or `FocusOut`; `detail` is 0 Ancestor, 1 Virtual, 2 Inferior, 3 Nonlinear, 4 NonlinearVirtual, 5 Pointer, 6 PointerRoot,
    /// 7 None; `mode` is 0 Normal, 1 Grab, 2 Ungrab, 3 WhileGrabbed.
    focus: struct { window: u32, focus_in: bool, detail: u8, mode: u8 },
    /// An extension's event (codes 64 and up), which only the extension's own code can tell apart: `kind` is the byte after the code, where
    /// XKB keeps its event type.
    extension: struct { code: u8, kind: u8 },
    expose: struct { window: u32, x: u16, y: u16, width: u16, height: u16, count: u16 },
    configure: struct { window: u32, x: i16, y: i16, width: u16, height: u16 },
    destroy: struct { window: u32 },
    map: struct { window: u32 },
    unmap: struct { window: u32 },
    property: struct { window: u32, atom: u32, deleted: bool },
    client_message: struct { window: u32, type: u32, format: u8, data: [20]u8 },
    /// A `GenericEvent` (code 35), which extensions such as XInput 2 use: the whole packet, header included. From
    /// `Conn.nextEvent` the bytes are valid until the next call of it.
    generic: struct { extension: u8, evtype: u16, bytes: []const u8 },
    other: u8,
};

fn rd16(b: []const u8, off: usize) u16 {
    return std.mem.readInt(u16, b[off..][0..2], .little);
}
fn rd32(b: []const u8, off: usize) u32 {
    return std.mem.readInt(u32, b[off..][0..4], .little);
}

/// Decodes the 32 bytes of an event (the high bit of the code, set on `SendEvent`'s, is ignored).
pub fn decodeEvent(p: *const [32]u8) Event {
    const code = p[0] & 0x7f;
    return switch (code) {
        2, 3 => .{ .key = .{ .window = rd32(p, 12), .keycode = p[1], .press = code == 2, .time = rd32(p, 4), .state = rd16(p, 28) } },
        9, 10 => .{ .focus = .{ .window = rd32(p, 4), .focus_in = code == 9, .detail = p[1], .mode = p[8] } },
        12 => .{ .expose = .{ .window = rd32(p, 4), .x = rd16(p, 8), .y = rd16(p, 10), .width = rd16(p, 12), .height = rd16(p, 14), .count = rd16(p, 16) } },
        17 => .{ .destroy = .{ .window = rd32(p, 8) } },
        18 => .{ .unmap = .{ .window = rd32(p, 8) } },
        19 => .{ .map = .{ .window = rd32(p, 8) } },
        22 => .{ .configure = .{ .window = rd32(p, 8), .x = @bitCast(rd16(p, 16)), .y = @bitCast(rd16(p, 18)), .width = rd16(p, 20), .height = rd16(p, 22) } },
        28 => .{ .property = .{ .window = rd32(p, 4), .atom = rd32(p, 8), .deleted = p[16] == 1 } },
        33 => .{ .client_message = .{ .window = rd32(p, 4), .type = rd32(p, 8), .format = p[1], .data = p[12..32].* } },
        64...127 => .{ .extension = .{ .code = code, .kind = p[1] } },
        else => .{ .other = code },
    };
}

/// One packet from the server, cut from the byte stream.
pub const Packet = union(enum) {
    /// The whole reply, its additional data included.
    reply: struct { seq: u16, bytes: []const u8 },
    err: XError,
    event: Event,
};

/// The length in bytes of the packet that starts `b`, or null when the 32-byte header is not all there yet. The packet may
/// extend beyond `b`.
pub fn packetLen(b: []const u8) ?usize {
    if (b.len < 32) return null;
    return switch (b[0]) {
        1, 35 => 32 + @as(usize, rd32(b, 4)) * 4,
        else => 32,
    };
}

/// The packet at the start of `b` and its length, or null if `b` holds less than one whole packet.
pub fn parsePacket(b: []const u8) ?struct { packet: Packet, len: usize } {
    const n = packetLen(b) orelse return null;
    if (b.len < n) return null;
    const p: Packet = switch (b[0]) {
        0 => .{ .err = .{ .code = b[1], .seq = rd16(b, 2), .resource = rd32(b, 4), .minor = rd16(b, 8), .major = b[10] } },
        1 => .{ .reply = .{ .seq = rd16(b, 2), .bytes = b[0..n] } },
        35 => .{ .event = .{ .generic = .{ .extension = b[1], .evtype = rd16(b, 8), .bytes = b[0..n] } } },
        else => .{ .event = decodeEvent(b[0..32]) },
    };
    return .{ .packet = p, .len = n };
}

// ---------------------------------------------------------------- setup

/// What the server told the client about itself and the screen of the display name.
pub const Setup = struct {
    resource_id_base: u32,
    resource_id_mask: u32,
    /// Longest request in 4-byte units.
    max_request_len: u16,
    min_keycode: u8,
    max_keycode: u8,
    root: u32,
    root_visual: u32,
    root_depth: u8,
    width: u16,
    height: u16,
};

/// The connection request: little-endian, protocol 11.0, with the authorisation `name` and `data`.
pub fn writeSetupRequest(w: *Writer, name: []const u8, data: []const u8) Writer.Error!void {
    try w.writeByte('l');
    try w.writeByte(0);
    try w.writeInt(u16, 11, .little);
    try w.writeInt(u16, 0, .little);
    try w.writeInt(u16, @intCast(name.len), .little);
    try w.writeInt(u16, @intCast(data.len), .little);
    try w.writeInt(u16, 0, .little);
    try w.writeAll(name);
    try writePad(w, name.len);
    try w.writeAll(data);
    try writePad(w, data.len);
}

/// The server's answer to the connection request.
pub const SetupReply = union(enum) {
    ok: Setup,
    /// The server refused (status 0, with a reason text) or wants more authentication (status 2).
    refused,
};

/// Parses a whole setup reply (8 header bytes and the additional data) for screen `screen`. A reply that is cut short, or has
/// no such screen, is `ProtocolError`.
pub fn parseSetup(b: []const u8, screen: u16) error{ProtocolError}!SetupReply {
    if (b.len < 8) return error.ProtocolError;
    switch (b[0]) {
        0, 2 => return .refused,
        1 => {},
        else => return error.ProtocolError,
    }
    if (b.len < 40) return error.ProtocolError;
    const vendor_len = rd16(b, 24);
    const nscreens = b[28];
    const nformats = b[29];
    if (screen >= nscreens) return error.ProtocolError;
    var p: usize = 40 + vendor_len + pad4(vendor_len) + @as(usize, nformats) * 8;
    var s: u16 = 0;
    while (true) : (s += 1) {
        if (b.len < p + 40) return error.ProtocolError;
        const ndepths = b[p + 39];
        if (s == screen) {
            return .{ .ok = .{
                .resource_id_base = rd32(b, 12),
                .resource_id_mask = rd32(b, 16),
                .max_request_len = rd16(b, 26),
                .min_keycode = b[34],
                .max_keycode = b[35],
                .root = rd32(b, p),
                .root_visual = rd32(b, p + 32),
                .root_depth = b[p + 38],
                .width = rd16(b, p + 20),
                .height = rd16(b, p + 22),
            } };
        }
        p += 40;
        for (0..ndepths) |_| {
            if (b.len < p + 8) return error.ProtocolError;
            p += 8 + @as(usize, rd16(b, p + 2)) * 24;
        }
    }
}

/// The `n`th resource id of a connection with this base and mask (a run of set bits), or null when `n` does not fit.
pub fn resourceId(base: u32, id_mask: u32, n: u32) ?u32 {
    if (id_mask == 0) return null;
    const shift: u5 = @intCast(@ctz(id_mask));
    if (n > id_mask >> shift) return null;
    return base | (n << shift);
}

/// The `Xft.dpi` the X resource database text sets, or null when it sets none or a bad one. The last of several settings wins.
pub fn xftDpi(resources: []const u8) ?f32 {
    var found: ?f32 = null;
    var lines = std.mem.splitScalar(u8, resources, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        const colon = std.mem.indexOfScalar(u8, line, ':') orelse continue;
        const key = std.mem.trim(u8, line[0..colon], " \t");
        if (!std.mem.eql(u8, key, "Xft.dpi") and !std.mem.eql(u8, key, "Xft*dpi")) continue;
        const v = std.fmt.parseFloat(f32, std.mem.trim(u8, line[colon + 1 ..], " \t")) catch continue;
        if (std.math.isFinite(v) and v > 0) found = v;
    }
    return found;
}

// ---------------------------------------------------------------- connection

/// Options for `Conn.connect`.
pub const Options = struct {
    /// The display name; null reads `DISPLAY`.
    display: ?[]const u8 = null,
    /// The authority file; null reads `XAUTHORITY`, else `$HOME/.Xauthority`.
    authority_file: ?[]const u8 = null,
    /// The cookie to send, instead of looking one up.
    cookie: ?[]const u8 = null,
    /// How long any one wait on the server may take.
    timeout_ms: u32 = 10_000,
    /// Connect here instead of to where `display` says (which still gives the display number and screen).
    address: ?Address = null,
};

/// A reply the server sent, owned by the caller.
pub const Reply = struct {
    bytes: []u8,
    alloc: Allocator,

    /// Frees the reply.
    pub fn deinit(self: Reply) void {
        self.alloc.free(self.bytes);
    }

    /// The reply's data byte (offset 1): `format` for `GetProperty`, `depth` for `GetGeometry`.
    pub fn data(self: Reply) u8 {
        return self.bytes[1];
    }

    /// The little-endian u32 at `off`.
    pub fn u32At(self: Reply, off: usize) u32 {
        return rd32(self.bytes, off);
    }

    /// The little-endian u16 at `off`.
    pub fn u16At(self: Reply, off: usize) u16 {
        return rd16(self.bytes, off);
    }
};

/// Where a server keeps an extension (`QueryExtension`).
pub const Extension = struct { major_opcode: u8, first_event: u8, first_error: u8 };

/// A window's size and place (`GetGeometry`).
pub const Geometry = struct { x: i16, y: i16, width: u16, height: u16, depth: u8 };

/// A window property's value, owned by the caller (free `value` with the connection's allocator).
pub const Property = struct {
    type: u32,
    format: u8,
    /// `value_len * format / 8` bytes, little-endian.
    value: []u8,
};

/// A connection to an X server.
pub const Conn = struct {
    alloc: Allocator,
    fd: i32,
    timeout_ms: u32,
    setup: Setup,
    /// Requests encoded and not yet sent.
    out: Writer.Allocating,
    inbuf: std.ArrayList(u8) = .empty,
    in_start: usize = 0,
    events: std.ArrayList(Event) = .empty,
    ev_head: usize = 0,
    replies: std.ArrayList(Reply) = .empty,
    /// Sequence number of the last request queued (the first is 1).
    seq: u32 = 0,
    next_id: u32 = 0,
    /// The server closed the socket.
    eof: bool = false,
    /// The bytes of the last `generic` event `nextEvent` returned, which it frees at its next call.
    held: []const u8 = &.{},
    /// Error packets not yet taken, oldest first: `awaitReply` takes its request's own, `sync` all of them. At most
    /// `max_errors`; past that the oldest but the first are dropped.
    errors: std.ArrayList(XError) = .empty,
    /// The error `RequestFailed` was last returned for.
    last_error: ?XError = null,

    /// Connects, authenticates and reads the setup.
    pub fn connect(alloc: Allocator, opts: Options) Error!Conn {
        const name = opts.display orelse std.mem.span(std.c.getenv("DISPLAY") orelse return error.BadDisplay);
        const d = try parseDisplay(name);
        var peer_buf: [16]u8 = undefined;
        const reached = try connectDisplay(d, opts, &peer_buf);
        errdefer _ = linux.close(reached.fd);

        var cookie_storage: ?[]u8 = null;
        defer if (cookie_storage) |c| alloc.free(c);
        const cookie: []const u8 = opts.cookie orelse blk: {
            cookie_storage = try lookupCookie(alloc, opts, d.number, reached);
            break :blk cookie_storage orelse &.{};
        };

        var self: Conn = .{
            .alloc = alloc,
            .fd = reached.fd,
            .timeout_ms = opts.timeout_ms,
            .setup = undefined,
            .out = .init(alloc),
        };
        errdefer self.freeBuffers();
        writeSetupRequest(&self.out.writer, if (cookie.len > 0) "MIT-MAGIC-COOKIE-1" else "", cookie) catch return error.OutOfMemory;
        try self.flush();
        // The reply's first 8 bytes say how many more there are.
        try self.fillTo(8);
        const total = 8 + @as(usize, rd16(self.inbuf.items[self.in_start..], 6)) * 4;
        try self.fillTo(total);
        const parsed = try parseSetup(self.inbuf.items[self.in_start..][0..total], d.screen);
        self.in_start += total;
        switch (parsed) {
            .refused => return error.AuthFailed,
            .ok => |s| self.setup = s,
        }
        return self;
    }

    /// Closes the socket and frees the buffers.
    pub fn deinit(self: *Conn) void {
        _ = linux.close(self.fd);
        self.freeBuffers();
    }

    fn freeBuffers(self: *Conn) void {
        self.out.deinit();
        self.inbuf.deinit(self.alloc);
        self.alloc.free(self.held);
        for (self.events.items[self.ev_head..]) |e| if (e == .generic) self.alloc.free(e.generic.bytes);
        self.events.deinit(self.alloc);
        self.errors.deinit(self.alloc);
        for (self.replies.items) |r| r.deinit();
        self.replies.deinit(self.alloc);
    }

    /// A fresh resource id.
    pub fn allocId(self: *Conn) Error!u32 {
        const id = resourceId(self.setup.resource_id_base, self.setup.resource_id_mask, self.next_id) orelse return error.OutOfIds;
        self.next_id += 1;
        return id;
    }

    // Requests ---------------------------------------------------------

    /// Appends the request `enc(&writer, args...)` writes, counting it as queued, and returns its sequence number (for
    /// `awaitReply`); a failure leaves the buffer as it was. This is how extensions' requests are sent.
    pub fn request(self: *Conn, comptime enc: anytype, args: anytype) Error!u32 {
        const mark = self.out.writer.end;
        errdefer self.out.writer.end = mark;
        @call(.auto, enc, .{&self.out.writer} ++ args) catch |e| switch (e) {
            error.WriteFailed => return error.OutOfMemory,
            error.RequestTooLong => return error.RequestTooLong,
        };
        self.seq +%= 1;
        return self.seq;
    }

    /// `QueryExtension`: where the extension `name` is, or null when the server does not have it.
    pub fn queryExtension(self: *Conn, name: []const u8) Error!?Extension {
        const r = try self.awaitReply(try self.request(req.queryExtension, .{name}));
        defer r.deinit();
        if (r.bytes[8] == 0) return null;
        return .{ .major_opcode = r.bytes[9], .first_event = r.bytes[10], .first_error = r.bytes[11] };
    }

    /// Queues `CreateWindow`.
    pub fn createWindow(self: *Conn, a: CreateWindowArgs) Error!void {
        _ = try self.request(req.createWindow, .{a});
    }

    /// Queues `ChangeWindowAttributes`.
    pub fn changeWindowAttributes(self: *Conn, window: u32, attrs: WindowAttrs) Error!void {
        _ = try self.request(req.changeWindowAttributes, .{ window, attrs });
    }

    /// Queues `DestroyWindow`.
    pub fn destroyWindow(self: *Conn, window: u32) Error!void {
        _ = try self.request(req.destroyWindow, .{window});
    }

    /// Queues `SetInputFocus` (`CurrentTime`).
    pub fn setInputFocus(self: *Conn, focus: u32, revert_to: u8) Error!void {
        _ = try self.request(req.setInputFocus, .{ focus, revert_to });
    }

    /// Queues `MapWindow`.
    pub fn mapWindow(self: *Conn, window: u32) Error!void {
        _ = try self.request(req.mapWindow, .{window});
    }

    /// Queues `UnmapWindow`.
    pub fn unmapWindow(self: *Conn, window: u32) Error!void {
        _ = try self.request(req.unmapWindow, .{window});
    }

    /// Queues `ConfigureWindow`.
    pub fn configureWindow(self: *Conn, window: u32, c: Configure) Error!void {
        _ = try self.request(req.configureWindow, .{ window, c });
    }

    /// Queues `ChangeProperty`.
    pub fn changeProperty(self: *Conn, window: u32, prop: u32, ty: u32, format: u8, mode: PropertyMode, data: []const u8) Error!void {
        _ = try self.request(req.changeProperty, .{ window, prop, ty, format, mode, data });
    }

    /// Queues `SendEvent`.
    pub fn sendEvent(self: *Conn, destination: u32, propagate: bool, event_mask: u32, event: *const [32]u8) Error!void {
        _ = try self.request(req.sendEvent, .{ destination, propagate, event_mask, event });
    }

    /// Interns `names` in one round trip: every request goes out before the first reply is read.
    pub fn internAtoms(self: *Conn, names: []const []const u8, out: []u32) Error!void {
        std.debug.assert(names.len == out.len);
        const first = self.seq +% 1;
        for (names) |n| _ = try self.request(req.internAtom, .{ n, false });
        for (out, 0..) |*o, i| {
            const r = try self.awaitReply(first +% @as(u32, @intCast(i)));
            defer r.deinit();
            o.* = r.u32At(8);
        }
    }

    /// `GetGeometry`.
    pub fn geometry(self: *Conn, drawable: u32) Error!Geometry {
        const r = try self.awaitReply(try self.request(req.getGeometry, .{drawable}));
        defer r.deinit();
        return .{ .x = @bitCast(r.u16At(12)), .y = @bitCast(r.u16At(14)), .width = r.u16At(16), .height = r.u16At(18), .depth = r.data() };
    }

    /// `TranslateCoordinates`: where the point (`x`, `y`) of `src` is in `dst`'s coordinates (null when the windows are on
    /// different screens).
    pub fn translate(self: *Conn, src: u32, dst: u32, x: i16, y: i16) Error!?struct { x: i16, y: i16 } {
        const r = try self.awaitReply(try self.request(req.translateCoordinates, .{ src, dst, x, y }));
        defer r.deinit();
        if (r.data() == 0) return null;
        return .{ .x = @bitCast(r.u16At(12)), .y = @bitCast(r.u16At(14)) };
    }

    /// Where the top-left corner of `window`'s client area is in root coordinates (`TranslateCoordinates`).
    pub fn rootPosition(self: *Conn, window: u32) Error!struct { x: i16, y: i16 } {
        const r = try self.awaitReply(try self.request(req.translateCoordinates, .{ window, self.setup.root, @as(i16, 0), @as(i16, 0) }));
        defer r.deinit();
        return .{ .x = @bitCast(r.u16At(12)), .y = @bitCast(r.u16At(14)) };
    }

    /// `GetImage`: the pixels of a rectangle of `drawable` as the server stores them (`ZPixmap`; on a 24-bit screen four bytes a
    /// pixel, blue first). Owned by the caller, freed with the connection's allocator. Reads what the screen holds, so a window
    /// must be mapped and unobscured (`BadMatch`, `RequestFailed`, otherwise).
    pub fn getImage(self: *Conn, drawable: u32, x: i16, y: i16, width: u16, height: u16) Error![]u8 {
        const r = try self.awaitReply(try self.request(req.getImage, .{ drawable, x, y, width, height }));
        defer r.deinit();
        const n = @min(@as(usize, r.u32At(4)) * 4, r.bytes.len - 32);
        return self.alloc.dupe(u8, r.bytes[32..][0..n]);
    }

    /// `GetProperty` of up to 1 MiB of `prop`. A property that does not exist has type 0 and an empty value. A reply whose
    /// value is longer than the reply is `ProtocolError`.
    pub fn property(self: *Conn, window: u32, prop: u32) Error!Property {
        const r = try self.awaitReply(try self.request(req.getProperty, .{ window, prop, 0, @as(u32, 1 << 18) }));
        defer r.deinit();
        const format = r.data();
        const n = @as(usize, r.u32At(16)) * (format / 8);
        if (n > r.bytes.len - 32) return error.ProtocolError;
        const value = try self.alloc.dupe(u8, r.bytes[32..][0..n]);
        return .{ .type = r.u32At(8), .format = format, .value = value };
    }

    /// Sends the queued requests. A failure (the server gone, or not reading within the timeout) may have cut a request off,
    /// which leaves the stream out of step with the server, so the connection is closed from then on (`ConnectionClosed`).
    pub fn flush(self: *Conn) Error!void {
        const bytes = self.out.written();
        var sent: usize = 0;
        defer self.out.clearRetainingCapacity();
        if (self.eof) return error.ConnectionClosed;
        errdefer self.eof = true;
        while (sent < bytes.len) {
            const rc = linux.sendto(self.fd, bytes[sent..].ptr, bytes.len - sent, linux.MSG.NOSIGNAL, null, 0);
            switch (linux.errno(rc)) {
                .SUCCESS => sent += rc,
                .INTR => {},
                .AGAIN => try self.waitFd(linux.POLL.OUT),
                else => {
                    self.eof = true;
                    return error.ConnectionClosed;
                },
            }
        }
    }

    // Replies, events, errors -------------------------------------------

    /// Waits for `events` on the socket for at most the timeout. A signal ends the wait early, without an error: every caller
    /// goes back to its `recv` or `send`, which says whether there is anything to do.
    fn waitFd(self: *Conn, events: i16) Error!void {
        var pfd = [_]linux.pollfd{.{ .fd = self.fd, .events = events }};
        const rc = linux.poll(&pfd, 1, @intCast(@min(self.timeout_ms, std.math.maxInt(i32))));
        const e = linux.errno(rc);
        if (e != .SUCCESS and e != .INTR) return error.ConnectionClosed;
        if (e == .SUCCESS and rc == 0) return error.Timeout;
    }

    /// One `recv` into the input buffer; returns whether it read anything. With `block` it waits for data (up to the
    /// timeout). The server closing the socket sets `eof` and is `ConnectionClosed`.
    fn readSome(self: *Conn, block: bool) Error!bool {
        if (self.eof) return error.ConnectionClosed;
        while (true) {
            try self.inbuf.ensureUnusedCapacity(self.alloc, 4096);
            const spare = self.inbuf.unusedCapacitySlice();
            const rc = linux.recvfrom(self.fd, spare.ptr, spare.len, linux.MSG.DONTWAIT, null, null);
            switch (linux.errno(rc)) {
                .SUCCESS => {
                    if (rc == 0) {
                        self.eof = true;
                        return error.ConnectionClosed;
                    }
                    self.inbuf.items.len += rc;
                    return true;
                },
                .INTR => {},
                .AGAIN => {
                    if (!block) return false;
                    try self.waitFd(linux.POLL.IN);
                },
                else => {
                    self.eof = true;
                    return error.ConnectionClosed;
                },
            }
        }
    }

    /// Blocks until the input buffer holds `n` bytes past `in_start`.
    fn fillTo(self: *Conn, n: usize) Error!void {
        while (self.inbuf.items.len - self.in_start < n) _ = try self.readSome(true);
    }

    /// Cuts the packets out of the input buffer: replies are kept for `awaitReply`, the first error recorded, events queued.
    fn parseInput(self: *Conn) Error!void {
        while (parsePacket(self.inbuf.items[self.in_start..])) |r| {
            switch (r.packet) {
                .reply => |p| {
                    const bytes = try self.alloc.dupe(u8, p.bytes);
                    errdefer self.alloc.free(bytes);
                    try self.replies.append(self.alloc, .{ .bytes = bytes, .alloc = self.alloc });
                },
                .err => |e| {
                    if (self.errors.items.len == max_errors) _ = self.errors.orderedRemove(1);
                    try self.errors.append(self.alloc, e);
                },
                .event => |e| switch (e) {
                    .generic => |g| {
                        // The packet lives in the input buffer, which is reused: keep a copy with the event.
                        const owned = try self.alloc.dupe(u8, g.bytes);
                        errdefer self.alloc.free(owned);
                        try self.events.append(self.alloc, .{ .generic = .{ .extension = g.extension, .evtype = g.evtype, .bytes = owned } });
                    },
                    else => try self.events.append(self.alloc, e),
                },
            }
            self.in_start += r.len;
        }
        if (self.in_start == self.inbuf.items.len) {
            self.inbuf.clearRetainingCapacity();
            self.in_start = 0;
        }
    }

    /// Reads what the server has sent, without waiting, and queues the events. `ConnectionClosed` once the server hung up;
    /// the events that arrived before are still queued.
    pub fn poll(self: *Conn) Error!void {
        var closed = false;
        while (true) {
            const got = self.readSome(false) catch |e| switch (e) {
                error.ConnectionClosed => {
                    closed = true;
                    break;
                },
                else => return e,
            };
            if (!got) break;
        }
        try self.parseInput();
        if (closed) return error.ConnectionClosed;
    }

    /// The next queued event.
    pub fn nextEvent(self: *Conn) ?Event {
        self.alloc.free(self.held);
        self.held = &.{};
        if (self.ev_head == self.events.items.len) return null;
        const e = self.events.items[self.ev_head];
        if (e == .generic) self.held = e.generic.bytes;
        self.ev_head += 1;
        if (self.ev_head == self.events.items.len) {
            self.events.clearRetainingCapacity();
            self.ev_head = 0;
        }
        return e;
    }

    /// Whether an event is queued.
    pub fn hasEvents(self: *const Conn) bool {
        return self.ev_head != self.events.items.len;
    }

    /// Sends the queued requests and waits for the reply to request number `seq`. An error packet for that request is
    /// `RequestFailed` (its details are in `last_error`).
    /// Replies to requests before `seq` that nobody took are dropped: requests are awaited in the order they were made.
    pub fn awaitReply(self: *Conn, seq: u32) Error!Reply {
        try self.flush();
        const want: u16 = @truncate(seq);
        while (true) {
            try self.parseInput();
            var i: usize = 0;
            while (i < self.replies.items.len) {
                const got = self.replies.items[i].u16At(2);
                if (got == want) return self.replies.swapRemove(i);
                if (isBefore(got, want)) self.replies.swapRemove(i).deinit() else i += 1;
            }
            for (self.errors.items, 0..) |e, j| if (e.seq == want) {
                self.last_error = self.errors.orderedRemove(j);
                return error.RequestFailed;
            };
            _ = try self.readSome(true);
        }
    }

    /// A round trip: everything queued is sent and the server has processed it, with the events it caused queued. The first
    /// error packet not yet taken (by `awaitReply` or an earlier `sync`) is `RequestFailed`, and the others are dropped.
    pub fn sync(self: *Conn) Error!void {
        const r = try self.awaitReply(try self.request(req.getInputFocus, .{}));
        r.deinit();
        try self.poll();
        if (self.errors.items.len > 0) {
            self.last_error = self.errors.items[0];
            self.errors.clearRetainingCapacity();
            return error.RequestFailed;
        }
    }
};

/// How many error packets a connection keeps untaken.
const max_errors = 64;

/// Whether sequence number `a` (low 16 bits) came before `b`, the counter wrapping.
fn isBefore(a: u16, b: u16) bool {
    const d = b -% a;
    return d != 0 and d < 0x8000;
}

// ---------------------------------------------------------------- sockets

/// A connected socket and what the authority file needs to know about where it leads.
pub const Reached = struct {
    fd: i32,
    local: bool,
    peer: []const u8,
};

fn sysFail(rc: usize) bool {
    return linux.errno(rc) != .SUCCESS;
}

/// Connects to the first of the display's sockets that accepts: the abstract and then the path socket for a local display.
fn connectDisplay(d: Display, opts: Options, peer_buf: *[16]u8) Error!Reached {
    if (opts.address) |a| return connectAddress(a, opts.timeout_ms, peer_buf);
    if (!d.tcp and (d.host.len == 0 or std.mem.eql(u8, d.host, "unix"))) {
        var path_buf: [32]u8 = undefined;
        const path = unixPath(&path_buf, d.number);
        // The abstract socket first, as libxcb and Xlib try it: a server that listens on both is the same server, and one that
        // listens on the abstract name only (Xvfb where /tmp/.X11-unix is read-only, as under WSLg) is only reachable that way.
        return connectAddress(.{ .abstract = path }, opts.timeout_ms, peer_buf) catch
            connectAddress(.{ .unix = path }, opts.timeout_ms, peer_buf);
    }
    const port = std.math.add(u16, 6000, d.number) catch return error.ConnectFailed;
    return connectAddress(.{ .tcp = .{ .host = d.host, .port = port } }, opts.timeout_ms, peer_buf);
}

/// Connects a stream socket to `a`, waiting up to `timeout_ms`; the socket is left non-blocking.
pub fn connectAddress(a: Address, timeout_ms: u32, peer_buf: *[16]u8) Error!Reached {
    return switch (a) {
        .unix => |p| connectLocal(p, false, timeout_ms, peer_buf),
        .abstract => |p| connectLocal(p, true, timeout_ms, peer_buf),
        .tcp => |t| connectTcp(t.host, t.port, timeout_ms, peer_buf),
    };
}

/// A unix socket at `name`, or in the abstract namespace (which has a NUL before the name and no terminator).
fn connectLocal(name: []const u8, abstract: bool, timeout_ms: u32, peer_buf: *[16]u8) Error!Reached {
    var sa: linux.sockaddr.un = .{ .path = @splat(0) };
    const skip: usize = @intFromBool(abstract);
    if (name.len + skip >= sa.path.len) return error.ConnectFailed;
    @memcpy(sa.path[skip..][0..name.len], name);
    const len: u32 = @intCast(@sizeOf(u16) + skip + name.len + @intFromBool(!abstract));
    const fd = try openSocket(linux.AF.UNIX);
    errdefer _ = linux.close(fd);
    try connectFd(fd, &sa, len, timeout_ms);
    return .{ .fd = fd, .local = true, .peer = peer_buf[0..0] };
}

fn openSocket(domain: u32) Error!i32 {
    const rc = linux.socket(domain, linux.SOCK.STREAM | linux.SOCK.CLOEXEC | linux.SOCK.NONBLOCK, 0);
    if (sysFail(rc)) return error.ConnectFailed;
    return @intCast(rc);
}

fn connectFd(fd: i32, sa: *const anyopaque, len: u32, timeout_ms: u32) Error!void {
    switch (linux.errno(linux.connect(fd, sa, len))) {
        .SUCCESS => return,
        .INPROGRESS, .INTR => {},
        else => return error.ConnectFailed,
    }
    var pfd = [_]linux.pollfd{.{ .fd = fd, .events = linux.POLL.OUT }};
    const n = linux.poll(&pfd, 1, @intCast(@min(timeout_ms, std.math.maxInt(i32))));
    if (sysFail(n) or n == 0) return error.ConnectFailed;
    var err: i32 = 0;
    var elen: u32 = @sizeOf(i32);
    if (sysFail(linux.getsockopt(fd, linux.SOL.SOCKET, linux.SO.ERROR, @ptrCast(&err), &elen)) or err != 0) return error.ConnectFailed;
}

fn isLoopback(bytes: []const u8) bool {
    if (bytes.len == 4) return bytes[0] == 127;
    return std.mem.eql(u8, bytes[0..15], &@as([15]u8, @splat(0))) and bytes[15] == 1;
}

fn connectTcp(host: []const u8, port: u16, timeout_ms: u32, peer_buf: *[16]u8) Error!Reached {
    var host_z: [256]u8 = undefined;
    var port_z: [8]u8 = undefined;
    if (host.len >= host_z.len) return error.ConnectFailed;
    @memcpy(host_z[0..host.len], host);
    host_z[host.len] = 0;
    const port_s = std.fmt.bufPrintSentinel(&port_z, "{d}", .{port}, 0) catch unreachable;
    var hints: std.c.addrinfo = std.mem.zeroes(std.c.addrinfo);
    hints.socktype = linux.SOCK.STREAM;
    hints.family = linux.AF.UNSPEC; // a stream socket then has an IPv4 or an IPv6 address
    var res: ?*std.c.addrinfo = null;
    if (@backingInt(std.c.getaddrinfo(@ptrCast(&host_z), port_s.ptr, &hints, &res)) != 0) return error.ConnectFailed;
    const head = res orelse return error.ConnectFailed;
    defer std.c.freeaddrinfo(head);
    var it: ?*std.c.addrinfo = head;
    while (it) |ai| : (it = ai.next) {
        const sa = ai.addr orelse continue;
        const fd = openSocket(@intCast(ai.family)) catch continue;
        connectFd(fd, sa, @intCast(ai.addrlen), timeout_ms) catch {
            _ = linux.close(fd);
            continue;
        };
        const peer: []const u8 = if (ai.family == linux.AF.INET) blk: {
            const in: *const linux.sockaddr.in = @ptrCast(@alignCast(sa));
            @memcpy(peer_buf[0..4], std.mem.asBytes(&in.addr));
            break :blk peer_buf[0..4];
        } else blk: {
            const in6: *const linux.sockaddr.in6 = @ptrCast(@alignCast(sa));
            peer_buf.* = in6.addr;
            break :blk peer_buf[0..16];
        };
        return .{ .fd = fd, .local = isLoopback(peer), .peer = peer };
    }
    return error.ConnectFailed;
}

/// This machine's host name in `buf` (empty if it cannot be had).
pub fn hostName(buf: *[64]u8) []const u8 {
    var u: linux.utsname = undefined;
    if (sysFail(linux.uname(&u))) return buf[0..0];
    const n = std.mem.indexOfScalar(u8, &u.nodename, 0) orelse u.nodename.len;
    @memcpy(buf[0..n], u.nodename[0..n]);
    return buf[0..n];
}

/// Reads a file whole (at most about 1 MiB), or null when it cannot be opened.
pub fn readFile(alloc: Allocator, path: []const u8) Error!?[]u8 {
    var z: [std.fs.max_path_bytes]u8 = undefined;
    if (path.len >= z.len) return null;
    @memcpy(z[0..path.len], path);
    z[path.len] = 0;
    const rc = linux.open(@ptrCast(&z), .{ .CLOEXEC = true }, 0);
    if (sysFail(rc)) return null;
    const fd: i32 = @intCast(rc);
    defer _ = linux.close(fd);
    var list: std.ArrayList(u8) = .empty;
    errdefer list.deinit(alloc);
    while (list.items.len < 1 << 20) {
        try list.ensureUnusedCapacity(alloc, 4096);
        const spare = list.unusedCapacitySlice();
        const n = linux.read(fd, spare.ptr, spare.len);
        if (sysFail(n) or n == 0) break;
        list.items.len += n;
    }
    return try list.toOwnedSlice(alloc);
}

/// An environment variable's value; an empty one counts as unset.
fn envNonEmpty(name: [*:0]const u8) ?[]const u8 {
    const v = std.mem.span(std.c.getenv(name) orelse return null);
    return if (v.len == 0) null else v;
}

/// A copy of the cookie the authority file holds for `reached`, or null.
fn lookupCookie(alloc: Allocator, opts: Options, number: u16, reached: Reached) Error!?[]u8 {
    var path_buf: [std.fs.max_path_bytes]u8 = undefined;
    const path: []const u8 = opts.authority_file orelse envNonEmpty("XAUTHORITY") orelse blk: {
        const home = envNonEmpty("HOME") orelse return null;
        break :blk std.fmt.bufPrint(&path_buf, "{s}/.Xauthority", .{home}) catch return null;
    };
    const file = (try readFile(alloc, path)) orelse return null;
    defer alloc.free(file);
    var host_buf: [64]u8 = undefined;
    const cookie = findCookie(file, .{ .number = number, .local = reached.local, .hostname = hostName(&host_buf), .peer = reached.peer }) orelse return null;
    return try alloc.dupe(u8, cookie);
}
