//! Test support for the key and focus tests: an Xvfb of the test's own with `DISPLAY` pointing at it, a second connection to poke it
//! with, key presses injected through XTEST, the keyboard layout set with `setxkbmap`, and input focus set with `SetInputFocus`
//! (Xvfb has no window manager).
const std = @import("std");
const input = @import("../input.zig");
const x11 = @import("x11.zig");
const xvfb = @import("xvfb.zig");
const T = std.testing;

const no_auth = "/nonexistent/Xauthority";

/// A server and a connection to it.
pub const Rig = struct {
    srv: xvfb.Server,
    poke: x11.Conn,
    xtest: u8,
    saved_xauth: ?[:0]u8,

    /// Starts the server, points `DISPLAY` at it and finds XTEST. `stop` undoes it.
    pub fn start() !*Rig {
        const self = try T.allocator.create(Rig);
        errdefer T.allocator.destroy(self);
        self.srv = try xvfb.Server.start(.{});
        errdefer self.srv.stop();
        self.saved_xauth = if (std.c.getenv("XAUTHORITY")) |p| try T.allocator.dupeSentinel(u8, std.mem.span(p), 0) else null;
        xvfb.setEnv("XAUTHORITY", no_auth);
        xvfb.useDisplay(&self.srv);
        self.poke = try x11.Conn.connect(T.allocator, .{ .display = self.srv.display(), .authority_file = no_auth });
        errdefer self.poke.deinit();
        self.xtest = (try self.poke.queryExtension("XTEST")).?.major_opcode;
        return self;
    }

    /// Stops the server.
    pub fn stop(self: *Rig) void {
        self.poke.deinit();
        xvfb.clearDisplay();
        xvfb.restoreEnv("XAUTHORITY", self.saved_xauth);
        if (self.saved_xauth) |p| T.allocator.free(p);
        self.srv.stop();
        T.allocator.destroy(self);
    }

    fn fakeInput(w: *std.Io.Writer, opcode: u8, kind: u8, detail: u8, x: i16, y: i16) x11.EncodeError!void {
        try w.writeAll(&.{ opcode, 2, 9, 0, kind, detail });
        try w.splatByteAll(0, 18); // pad, time 0, root 0 (current), pad
        try w.writeInt(i16, x, .little);
        try w.writeInt(i16, y, .little);
        try w.splatByteAll(0, 8); // pad, device 0
    }

    /// Moves the pointer to (`x`, `y`) of the root and presses button 1.
    pub fn clickAt(self: *Rig, x: i16, y: i16) !void {
        _ = try self.poke.request(fakeInput, .{ self.xtest, @as(u8, 6), @as(u8, 0), x, y });
        _ = try self.poke.request(fakeInput, .{ self.xtest, @as(u8, 4), @as(u8, 1), @as(i16, 0), @as(i16, 0) });
        _ = try self.poke.request(fakeInput, .{ self.xtest, @as(u8, 5), @as(u8, 1), @as(i16, 0), @as(i16, 0) });
        try self.poke.sync();
    }

    /// Presses or releases the key with X11 `keycode`, as the server's keyboard would.
    pub fn fakeKey(self: *Rig, keycode: u8, press: bool) !void {
        _ = try self.poke.request(fakeInput, .{ self.xtest, @as(u8, if (press) 2 else 3), keycode, @as(i16, 0), @as(i16, 0) });
        try self.poke.sync();
    }

    /// Presses or releases `key` (its evdev code plus 8 is the keycode).
    pub fn fakeKeyOf(self: *Rig, key: input.Key, press: bool) !void {
        try self.fakeKey(@intCast(input.evdevFromKey(key).? + 8), press);
    }

    /// Gives `window` the input focus.
    pub fn setFocus(self: *Rig, window: u32) !void {
        try self.poke.setInputFocus(window, 0);
        try self.poke.sync();
    }

    /// The window that has the input focus (0 `None`, 1 `PointerRoot`).
    pub fn focus(self: *Rig) !u32 {
        const r = try self.poke.awaitReply(try self.poke.request(x11.req.getInputFocus, .{}));
        defer r.deinit();
        return r.u32At(8);
    }

    fn grabKeyboard(w: *std.Io.Writer, window: u32) x11.EncodeError!void {
        try w.writeAll(&.{ 31, 0, 4, 0 });
        try w.writeInt(u32, window, .little);
        try w.writeInt(u32, 0, .little); // CurrentTime
        try w.writeAll(&.{ 1, 1, 0, 0 }); // asynchronous
    }

    fn ungrabKeyboard(w: *std.Io.Writer) x11.EncodeError!void {
        try w.writeAll(&.{ 32, 0, 2, 0, 0, 0, 0, 0 });
    }

    /// Grabs the keyboard for `window`, which moves the focus away with `NotifyGrab`.
    pub fn grab(self: *Rig, window: u32) !void {
        const r = try self.poke.awaitReply(try self.poke.request(grabKeyboard, .{window}));
        defer r.deinit();
        try T.expectEqual(@as(u8, 0), r.data()); // Success
    }

    /// Ends the grab, which moves the focus back with `NotifyUngrab`.
    pub fn ungrab(self: *Rig) !void {
        _ = try self.poke.request(ungrabKeyboard, .{});
        try self.poke.sync();
    }

    /// Runs `setxkbmap` against the server with `args` (`-layout fr`, `-option ctrl:nocaps`).
    pub fn setxkbmap(self: *Rig, args: []const []const u8) !void {
        var argv: [8][]const u8 = undefined;
        argv[0] = "setxkbmap";
        argv[1] = "-display";
        argv[2] = self.srv.display();
        for (args, 3..) |a, i| argv[i] = a;
        const io = T.io;
        var child = std.process.spawn(io, .{ .argv = argv[0 .. 3 + args.len], .stdin = .ignore, .stdout = .ignore, .stderr = .ignore }) catch |e| {
            std.debug.print("the key tests need setxkbmap on PATH: {s}\n", .{@errorName(e)});
            return error.SetxkbmapUnavailable;
        };
        const term = try child.wait(io);
        try T.expectEqual(std.process.Child.Term{ .exited = 0 }, term);
    }
};
