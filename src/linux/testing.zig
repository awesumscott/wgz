//! X11 test support, exported as `wgz.linux.testing` for the tests of wgz and of the programs that use its Linux windows.
//!
//! `Server` is an Xvfb of the test's own (no display number to collide on, none left behind when the test dies); `Rig` is a server
//! with `DISPLAY` pointing at it and one connection to poke it with: pointer and key events through XTEST, `SetInputFocus`,
//! `GetImage` pixels, the close request a window manager sends, and `setxkbmap`. Xvfb has no window manager, so a window's
//! position and focus are the test's to set. Xvfb is found on `PATH` or named by `WGZ_XVFB`; without it `start` fails
//! (`error.XvfbUnavailable`, naming it on stderr), it never skips. Everything here is for tests: it allocates from
//! `std.testing.allocator`, and tests run one at a time because `DISPLAY` and `XAUTHORITY` are process state.
const std = @import("std");
const input = @import("wgz_input");
const x11 = @import("x11.zig");
const xvfb = @import("xvfb.zig");
const T = std.testing;

/// The X11 wire client, the type of `Rig.poke`.
pub const Conn = x11.Conn;
/// A running Xvfb, which ends with the process that started it (`-terminate` and a held connection).
pub const Server = xvfb.Server;
/// How `Server.start` starts a server.
pub const Options = xvfb.Options;
/// Set by tests of a failure they expect, so `Server.start` does not print its message.
pub const quiet_failures = &xvfb.quiet_failures;
/// Points `DISPLAY` at a server.
pub const useDisplay = xvfb.useDisplay;
/// Makes `DISPLAY` empty, which wgz treats as unset.
pub const clearDisplay = xvfb.clearDisplay;
/// Sets an environment variable.
pub const setEnv = xvfb.setEnv;
/// Puts an environment variable back to what it was (empty when it was unset).
pub const restoreEnv = xvfb.restoreEnv;

/// A fake fcitx5 or ibus daemon for driving a window's IME (`ime_fake.zig`), and `Env`, which points a window at it.
pub const ime = @import("ime_fake.zig");

const no_auth = "/nonexistent/Xauthority";

/// A server and a connection to it.
pub const Rig = struct {
    /// The server.
    srv: xvfb.Server,
    /// A connection of the test's own, which sends the input and reads the screen. It selects no events unless the test asks.
    poke: x11.Conn,
    /// The major opcode of XTEST.
    xtest: u8,
    saved_xauth: ?[:0]u8,

    /// Starts the server with `opts`, points `DISPLAY` and `XAUTHORITY` at it (the server takes any client, and a cookie file of
    /// the desktop's would be the wrong one) and finds XTEST (`error.XvfbNoXtest` when the server has none). `stop` undoes it.
    pub fn start(opts: xvfb.Options) !*Rig {
        const self = try T.allocator.create(Rig);
        errdefer T.allocator.destroy(self);
        self.srv = try xvfb.Server.start(opts);
        errdefer self.srv.stop();
        self.saved_xauth = if (std.c.getenv("XAUTHORITY")) |p| try T.allocator.dupeSentinel(u8, std.mem.span(p), 0) else null;
        errdefer if (self.saved_xauth) |p| T.allocator.free(p);
        xvfb.setEnv("XAUTHORITY", no_auth);
        errdefer xvfb.restoreEnv("XAUTHORITY", self.saved_xauth);
        xvfb.useDisplay(&self.srv);
        errdefer xvfb.clearDisplay();
        self.poke = try x11.Conn.connect(T.allocator, .{ .display = self.srv.display(), .authority_file = no_auth });
        errdefer self.poke.deinit();
        self.xtest = (try self.poke.queryExtension("XTEST") orelse return error.XvfbNoXtest).major_opcode;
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

    /// The atom named `name`, interned on the server.
    pub fn atom(self: *Rig, name: []const u8) !u32 {
        var a: [1]u32 = undefined;
        try self.poke.internAtoms(&.{name}, &a);
        return a[0];
    }

    /// Writes `text` (`Xft.dpi: 144`) as the root's `RESOURCE_MANAGER` property, which is where a window finds its scale.
    pub fn setResources(self: *Rig, text: []const u8) !void {
        try self.poke.changeProperty(self.poke.setup.root, x11.atom.RESOURCE_MANAGER, x11.atom.STRING, 8, .replace, text);
        try self.poke.sync();
    }

    /// The geometry of `drawable`, relative to its parent.
    pub fn geometry(self: *Rig, drawable: u32) !x11.Geometry {
        return self.poke.geometry(drawable);
    }

    /// The pixels of the `width` x `height` region of `drawable` at (`x`, `y`), four bytes each in the screen's order (blue first on
    /// a 24-bit screen, the top byte unused), rows in order. The caller frees them with `std.testing.allocator`.
    pub fn getImage(self: *Rig, drawable: u32, x: i16, y: i16, width: u16, height: u16) ![]u8 {
        return self.poke.getImage(drawable, x, y, width, height);
    }

    /// What a window manager's close button sends `window`: a `WM_PROTOCOLS` client message carrying `WM_DELETE_WINDOW`. Returns
    /// once the server has handled it.
    pub fn requestClose(self: *Rig, window: u32) !void {
        const ev = x11.clientMessageEvent(window, try self.atom("WM_PROTOCOLS"), .{ try self.atom("WM_DELETE_WINDOW"), 0, 0, 0, 0 });
        try self.poke.sendEvent(window, false, 0, &ev);
        try self.poke.sync();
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

    /// Runs `setxkbmap` against the server with `args` (`-layout fr`, `-option ctrl:nocaps`), at most 5
    /// (`error.TooManyArguments`).
    pub fn setxkbmap(self: *Rig, args: []const []const u8) !void {
        var argv: [8][]const u8 = undefined;
        if (args.len > argv.len - 3) return error.TooManyArguments;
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
