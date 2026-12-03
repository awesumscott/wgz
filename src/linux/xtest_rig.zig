//! Test support for the tests that drive a server with input: an Xvfb of the test's own with `DISPLAY` pointing at it, a second
//! connection to poke it with, pointer and key events injected through XTEST, the keyboard layout set with `setxkbmap`, and input
//! focus set with `SetInputFocus` (Xvfb has no window manager).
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

    /// Starts the server with `opts`, points `DISPLAY` at it and finds XTEST. `stop` undoes it.
    pub fn start(opts: xvfb.Options) !*Rig {
        const self = try T.allocator.create(Rig);
        errdefer T.allocator.destroy(self);
        self.srv = try xvfb.Server.start(opts);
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

    fn fakeInput(w: *std.Io.Writer, xtest: u8, ty: u8, detail: u8, root: u32, x: i16, y: i16) x11.EncodeError!void {
        try w.writeAll(&.{ xtest, 2, 9, 0, ty, detail, 0, 0 });
        try w.writeInt(u32, 0, .little); // now
        try w.writeInt(u32, root, .little);
        try w.splatByteAll(0, 8);
        try w.writeInt(i16, x, .little);
        try w.writeInt(i16, y, .little);
        try w.splatByteAll(0, 8);
    }

    /// `XTestFakeInput`: a core event type (2 key press, 3 release, 4 button press, 5 release, 6 motion), its detail (keycode or
    /// button), and the position for motion. Returns once the server has handled it.
    pub fn fake(self: *Rig, ty: u8, detail: u8, x: i16, y: i16) !void {
        _ = try self.poke.request(fakeInput, .{ self.xtest, ty, detail, self.poke.setup.root, x, y });
        try self.poke.sync();
    }

    /// Moves the pointer to (`x`, `y`) of the root.
    pub fn move(self: *Rig, x: i16, y: i16) !void {
        try self.fake(6, 0, x, y);
    }

    /// Presses or releases pointer button `n`.
    pub fn button(self: *Rig, n: u8, press: bool) !void {
        try self.fake(if (press) 4 else 5, n, 0, 0);
    }

    /// Presses or releases the key with X11 `keycode`, as the server's keyboard would.
    pub fn fakeKey(self: *Rig, keycode: u8, press: bool) !void {
        try self.fake(if (press) 2 else 3, keycode, 0, 0);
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
        var child = try std.process.spawn(io, .{ .argv = argv[0 .. 3 + args.len], .stdin = .ignore, .stdout = .ignore, .stderr = .ignore });
        const term = try child.wait(io);
        try T.expectEqual(std.process.Child.Term{ .exited = 0 }, term);
    }
};
