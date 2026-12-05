//! RANDR 1.3 to 1.5 on the X11 wire, for one thing: the refresh interval of the display a window is on
//! (`Metrics.refresh_ns`, see `docs/design/linux-window.md`). The screen's CRTCs (`GetScreenResourcesCurrent`, `GetCrtcInfo`)
//! give each active one's rectangle and mode; a point in root coordinates, the window's centre, picks the CRTC, and its mode's
//! dot clock and totals the interval. A server without RANDR, or with one older than 1.3, is not an error: the interval is
//! unknown (0).
//!
//! Everything but `Randr.init` and `Randr.refresh` is a pure function of bytes.
const std = @import("std");
const Writer = std.Io.Writer;
const x11 = @import("x11.zig");

/// The extension's name for `QueryExtension`.
pub const extension_name = "RANDR";

/// The version asked for; 1.3 (`GetScreenResourcesCurrent`) is the least that is used.
pub const version_major: u32 = 1;
pub const version_minor: u32 = 5;

/// Whether a server answering `QueryVersion` with `major`.`minor` has what is used.
pub fn versionOk(major: u32, minor: u32) bool {
    return major > 1 or (major == 1 and minor >= 3);
}

/// `SelectInput` event masks: `RRScreenChangeNotify` (the screen's size or rotation), `RRNotify` for a CRTC (mode, position) and
/// for an output.
pub const select = struct {
    pub const screen_change: u16 = 1;
    pub const crtc_change: u16 = 2;
    pub const output_change: u16 = 4;
};

/// `ModeInfo.flags` bits that change the rate of a mode.
pub const mode_flag = struct {
    pub const interlace: u32 = 0x10;
    pub const double_scan: u32 = 0x20;
};

/// The most CRTCs read; a server with more has the rest ignored.
pub const max_crtcs = 16;

/// The size of a `MODEINFO` on the wire.
pub const mode_info_len = 32;

/// A display mode as the server sends it (`MODEINFO`): the fields that give its rate, and its size.
pub const ModeInfo = struct {
    id: u32 = 0,
    width: u16 = 0,
    height: u16 = 0,
    dot_clock: u32 = 0,
    h_sync_start: u16 = 0,
    h_sync_end: u16 = 0,
    h_total: u16 = 0,
    h_skew: u16 = 0,
    v_sync_start: u16 = 0,
    v_sync_end: u16 = 0,
    v_total: u16 = 0,
    flags: u32 = 0,

    /// Reads the 32 bytes of a `MODEINFO`.
    pub fn parse(b: *const [mode_info_len]u8) ModeInfo {
        return .{
            .id = rd32(b, 0),
            .width = rd16(b, 4),
            .height = rd16(b, 6),
            .dot_clock = rd32(b, 8),
            .h_sync_start = rd16(b, 12),
            .h_sync_end = rd16(b, 14),
            .h_total = rd16(b, 16),
            .h_skew = rd16(b, 18),
            .v_sync_start = rd16(b, 20),
            .v_sync_end = rd16(b, 22),
            .v_total = rd16(b, 24),
            .flags = rd32(b, 28),
        };
    }

    /// Writes the 32 bytes of a `MODEINFO` whose name is `name_len` long.
    pub fn write(self: ModeInfo, w: *Writer, name_len: u16) Writer.Error!void {
        try w.writeInt(u32, self.id, .little);
        try w.writeInt(u16, self.width, .little);
        try w.writeInt(u16, self.height, .little);
        try w.writeInt(u32, self.dot_clock, .little);
        try w.writeInt(u16, self.h_sync_start, .little);
        try w.writeInt(u16, self.h_sync_end, .little);
        try w.writeInt(u16, self.h_total, .little);
        try w.writeInt(u16, self.h_skew, .little);
        try w.writeInt(u16, self.v_sync_start, .little);
        try w.writeInt(u16, self.v_sync_end, .little);
        try w.writeInt(u16, self.v_total, .little);
        try w.writeInt(u16, name_len, .little);
        try w.writeInt(u32, self.flags, .little);
    }

    /// The refresh interval in nanoseconds, the way `xrandr` computes the rate: `dot_clock / (h_total * v_total)` hertz, the
    /// frame twice as long for double scan and the field rate twice the frame rate for interlace. 0 (unknown) when the dot clock
    /// or a total is zero (Xvfb's mode is that), or for an interval over a second.
    pub fn refreshNs(self: ModeInfo) u32 {
        const clock = @as(u64, self.dot_clock) * (if (self.flags & mode_flag.interlace != 0) @as(u64, 2) else 1);
        const frame = @as(u64, self.h_total) * self.v_total * (if (self.flags & mode_flag.double_scan != 0) @as(u64, 2) else 1);
        if (clock == 0 or frame == 0) return 0;
        const ns = (frame * 1_000_000_000 + clock / 2) / clock;
        return if (ns > 1_000_000_000) 0 else @intCast(ns);
    }
};

/// An active CRTC: where it is in root coordinates and the refresh interval of its mode (0 when unknown).
pub const Monitor = struct { x: i16, y: i16, width: u16, height: u16, refresh_ns: u32 };

/// The active CRTCs of a screen.
pub const Layout = struct {
    items: [max_crtcs]Monitor = undefined,
    len: usize = 0,

    /// The refresh interval of the display at the root-coordinate point (`x`, `y`): that of the CRTC whose rectangle contains it.
    /// Where CRTCs overlap (a mirrored pair) the slowest is the rate a window presents at, so the longest interval wins, and
    /// one with an unknown interval is passed over. 0 (unknown) when no CRTC contains the point or none that does has a rate.
    pub fn refreshAt(self: *const Layout, x: i32, y: i32) u32 {
        var best: u32 = 0;
        for (self.items[0..self.len]) |m| {
            if (x < m.x or y < m.y or x >= @as(i32, m.x) + m.width or y >= @as(i32, m.y) + m.height) continue;
            best = @max(best, m.refresh_ns);
        }
        return best;
    }

    /// Adds the CRTC a `GetCrtcInfo` reply describes, whose mode is looked up in `resources` (a `GetScreenResourcesCurrent` reply).
    /// A CRTC that is off (mode 0, or no size) or a reply that is short is left out.
    pub fn add(self: *Layout, crtc_info: []const u8, resources: []const u8) void {
        if (self.len == max_crtcs or crtc_info.len < 32 or crtc_info[1] != 0) return;
        const mode = rd32(crtc_info, 20);
        const w = rd16(crtc_info, 16);
        const h = rd16(crtc_info, 18);
        if (mode == 0 or w == 0 or h == 0) return;
        const info = findMode(resources, mode);
        self.items[self.len] = .{
            .x = @bitCast(rd16(crtc_info, 12)),
            .y = @bitCast(rd16(crtc_info, 14)),
            .width = w,
            .height = h,
            .refresh_ns = if (info) |m| m.refreshNs() else 0,
        };
        self.len += 1;
    }
};

fn rd16(b: []const u8, off: usize) u16 {
    return std.mem.readInt(u16, b[off..][0..2], .little);
}
fn rd32(b: []const u8, off: usize) u32 {
    return std.mem.readInt(u32, b[off..][0..4], .little);
}

/// The CRTC ids of a `GetScreenResourcesCurrent` reply, at most `max_crtcs`.
pub fn crtcIds(resources: []const u8, out: *[max_crtcs]u32) []const u32 {
    if (resources.len < 32) return out[0..0];
    const n = @min(rd16(resources, 16), max_crtcs, (resources.len - 32) / 4);
    for (out[0..n], 0..) |*id, i| id.* = rd32(resources, 32 + i * 4);
    return out[0..n];
}

/// The mode `id` of a `GetScreenResourcesCurrent` reply, null when it is not there or the reply is short.
pub fn findMode(resources: []const u8, id: u32) ?ModeInfo {
    if (resources.len < 32) return null;
    const crtcs: usize = rd16(resources, 16);
    const outputs: usize = rd16(resources, 18);
    const modes: usize = rd16(resources, 20);
    const start = 32 + (crtcs + outputs) * 4;
    for (0..modes) |i| {
        const at = start + i * mode_info_len;
        if (at + mode_info_len > resources.len) return null;
        const m = ModeInfo.parse(resources[at..][0..mode_info_len]);
        if (m.id == id) return m;
    }
    return null;
}

// ---------------------------------------------------------------- requests

/// Encoders of the RANDR requests; `opcode` is the extension's major opcode from `QueryExtension`.
pub const req = struct {
    /// `QueryVersion` (minor opcode 0).
    pub fn queryVersion(w: *Writer, opcode: u8, major: u32, minor: u32) x11.EncodeError!void {
        try w.writeAll(&.{ opcode, 0, 3, 0 });
        try w.writeInt(u32, major, .little);
        try w.writeInt(u32, minor, .little);
    }

    /// `SelectInput` (4) of the events in `mask` (`select`) on `window`.
    pub fn selectInput(w: *Writer, opcode: u8, window: u32, mask: u16) x11.EncodeError!void {
        try w.writeAll(&.{ opcode, 4, 3, 0 });
        try w.writeInt(u32, window, .little);
        try w.writeInt(u16, mask, .little);
        try w.writeInt(u16, 0, .little);
    }

    /// `GetScreenResourcesCurrent` (25) of the screen of `window`.
    pub fn getScreenResourcesCurrent(w: *Writer, opcode: u8, window: u32) x11.EncodeError!void {
        try w.writeAll(&.{ opcode, 25, 2, 0 });
        try w.writeInt(u32, window, .little);
    }

    /// `GetCrtcInfo` (20); the configuration timestamp is the one the resources reply carried.
    pub fn getCrtcInfo(w: *Writer, opcode: u8, crtc: u32, config_timestamp: u32) x11.EncodeError!void {
        try w.writeAll(&.{ opcode, 20, 3, 0 });
        try w.writeInt(u32, crtc, .little);
        try w.writeInt(u32, config_timestamp, .little);
    }

    /// `CreateMode` (16): a mode of this client, which the server drops when the client goes unless an output has it.
    pub fn createMode(w: *Writer, opcode: u8, window: u32, mode: ModeInfo, name: []const u8) x11.EncodeError!void {
        const pad = (4 - (name.len & 3)) & 3;
        const words = 10 + (name.len + pad) / 4;
        if (words > 0xFFFF) return error.RequestTooLong;
        try w.writeAll(&.{ opcode, 16 });
        try w.writeInt(u16, @intCast(words), .little);
        try w.writeInt(u32, window, .little);
        try mode.write(w, @intCast(name.len));
        try w.writeAll(name);
        try w.splatByteAll(0, pad);
    }

    /// `AddOutputMode` (18).
    pub fn addOutputMode(w: *Writer, opcode: u8, output: u32, mode: u32) x11.EncodeError!void {
        try w.writeAll(&.{ opcode, 18, 3, 0 });
        try w.writeInt(u32, output, .little);
        try w.writeInt(u32, mode, .little);
    }

    /// `SetCrtcConfig` (21) to `mode` at (`x`, `y`), unrotated, driving `outputs`; times are `CurrentTime` for the request and
    /// `config_timestamp` (from the resources reply) for the configuration.
    pub fn setCrtcConfig(w: *Writer, opcode: u8, crtc: u32, config_timestamp: u32, x: i16, y: i16, mode: u32, outputs: []const u32) x11.EncodeError!void {
        try w.writeAll(&.{ opcode, 21 });
        try w.writeInt(u16, @intCast(7 + outputs.len), .little);
        try w.writeInt(u32, crtc, .little);
        try w.writeInt(u32, 0, .little);
        try w.writeInt(u32, config_timestamp, .little);
        try w.writeInt(i16, x, .little);
        try w.writeInt(i16, y, .little);
        try w.writeInt(u32, mode, .little);
        try w.writeInt(u16, 1, .little); // Rotate_0
        try w.writeInt(u16, 0, .little);
        for (outputs) |o| try w.writeInt(u32, o, .little);
    }
};

// ---------------------------------------------------------------- the extension on a connection

/// RANDR on a connection: what it has told us of the screen's CRTCs.
pub const Randr = struct {
    opcode: u8,
    /// The event code of `RRScreenChangeNotify`; `RRNotify` is the next.
    first_event: u8,
    layout: Layout = .{},

    /// Finds the extension, asks for its change events on the root and reads the CRTCs. Null when the server has no RANDR or one
    /// older than 1.3.
    pub fn init(conn: *x11.Conn) x11.Error!?Randr {
        const ext = (try conn.queryExtension(extension_name)) orelse return null;
        const v = try conn.awaitReply(try conn.request(req.queryVersion, .{ ext.major_opcode, version_major, version_minor }));
        const ok = versionOk(v.u32At(8), v.u32At(12));
        v.deinit();
        if (!ok) return null;
        var self: Randr = .{ .opcode = ext.major_opcode, .first_event = ext.first_event };
        _ = try conn.request(req.selectInput, .{ self.opcode, conn.setup.root, select.screen_change | select.crtc_change | select.output_change });
        try self.refresh(conn);
        return self;
    }

    /// Reads the CRTCs again (after `isChange`).
    pub fn refresh(self: *Randr, conn: *x11.Conn) x11.Error!void {
        const res = try conn.awaitReply(try conn.request(req.getScreenResourcesCurrent, .{ self.opcode, conn.setup.root }));
        defer res.deinit();
        var ids: [max_crtcs]u32 = undefined;
        const crtcs = crtcIds(res.bytes, &ids);
        const config_timestamp = res.u32At(12);
        var seqs: [max_crtcs]u32 = undefined;
        for (crtcs, 0..) |c, i| seqs[i] = try conn.request(req.getCrtcInfo, .{ self.opcode, c, config_timestamp });
        var layout: Layout = .{};
        for (seqs[0..crtcs.len]) |seq| {
            // A CRTC that went away since the resources were read is one fewer, not a failure.
            const r = conn.awaitReply(seq) catch |e| switch (e) {
                error.RequestFailed => continue,
                else => return e,
            };
            defer r.deinit();
            layout.add(r.bytes, res.bytes);
        }
        self.layout = layout;
    }

    /// Whether an extension event (`Event.extension`'s `code`) is one of RANDR's, which say the CRTCs may have changed.
    pub fn isChange(self: *const Randr, code: u8) bool {
        return code == self.first_event or code == self.first_event + 1;
    }

    /// The refresh interval of the display at the root-coordinate point (`x`, `y`); see `Layout.refreshAt`.
    pub fn refreshAt(self: *const Randr, x: i32, y: i32) u32 {
        return self.layout.refreshAt(x, y);
    }
};
