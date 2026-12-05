//! Test support: each test starts an Xvfb of its own (`-displayfd`, so the server picks a free display and parallel worktrees
//! never collide). The server listens on its abstract socket only (`-nolisten unix`): `/tmp/.X11-unix` is read-only under WSLg. Xvfb is a gate prerequisite like `python3`: it is found on `PATH` or named by `WGZ_XVFB`, and without it
//! the tests that need it fail, naming it; they never skip.
const std = @import("std");
const linux = std.os.linux;
const x11 = @import("x11.zig");

extern "c" fn setenv(name: [*:0]const u8, value: [*:0]const u8, overwrite: c_int) c_int;

/// Set by the tests of this file's own failures, which expect them and need no message.
pub var quiet_failures = false;

/// How to start a server.
pub const Options = struct {
    /// `-auth`: the server's authority file (it then refuses clients without a cookie from it).
    auth_file: ?[]const u8 = null,
    /// `-listen tcp`: also accept TCP connections on port 6000 + the display number.
    tcp: bool = false,
    /// More command-line arguments for Xvfb (`-extension`, `XTEST`), at most 8.
    args: []const []const u8 = &.{},
};

/// The cookie of the first `MIT-MAGIC-COOKIE-1` record of authority file `path`, copied into `buf`.
fn firstCookie(path: []const u8, buf: *[64]u8) ?[]const u8 {
    var file: [512]u8 = undefined;
    var z: [std.fs.max_path_bytes:0]u8 = undefined;
    if (path.len >= z.len) return null;
    @memcpy(z[0..path.len], path);
    z[path.len] = 0;
    const rc = linux.open(&z, .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0);
    if (linux.errno(rc) != .SUCCESS) return null;
    const fd: i32 = @intCast(rc);
    defer _ = linux.close(fd);
    const n = linux.read(fd, &file, file.len);
    if (linux.errno(n) != .SUCCESS) return null;
    var it: x11.AuthIterator = .{ .bytes = file[0..n] };
    while (it.next()) |e| {
        if (!std.mem.eql(u8, e.name, "MIT-MAGIC-COOKIE-1") or e.data.len > buf.len) continue;
        @memcpy(buf[0..e.data.len], e.data);
        return buf[0..e.data.len];
    }
    return null;
}

/// A running Xvfb.
pub const Server = struct {
    child: std.process.Child,
    number: u16,
    name_buf: [16]u8 = undefined,
    name_len: usize = 0,
    /// A connection held from `start` to `stop`: the server runs with `-terminate`, so it exits when its last client goes, and
    /// this one goes with the process however it dies (a panic, a kill), so no server outlives its test. Null once closed.
    holder: ?x11.Conn = null,

    /// The display name (`:N`) clients connect to.
    pub fn display(self: *const Server) []const u8 {
        return self.name_buf[0..self.name_len];
    }

    /// Starts Xvfb and waits until it has printed the number of the display it took.
    pub fn start(opts: Options) !Server {
        var exe: []const u8 = "Xvfb";
        if (std.c.getenv("WGZ_XVFB")) |p| if (p[0] != 0) {
            exe = std.mem.span(p);
        };
        var argv: [24][]const u8 = undefined;
        var n: usize = 0;
        for ([_][]const u8{ exe, "-displayfd", "1", "-screen", "0", "1024x768x24", "-terminate", "-nolisten", "unix" }) |a| {
            argv[n] = a;
            n += 1;
        }
        if (opts.auth_file) |f| {
            argv[n] = "-auth";
            argv[n + 1] = f;
            n += 2;
        }
        if (opts.tcp) {
            argv[n] = "-listen";
            argv[n + 1] = "tcp";
            n += 2;
        }
        if (opts.args.len > argv.len - n) return error.TooManyArguments;
        for (opts.args) |a| {
            argv[n] = a;
            n += 1;
        }
        const io = std.testing.io;
        var child = std.process.spawn(io, .{ .argv = argv[0..n], .stdin = .ignore, .stdout = .pipe, .stderr = .ignore }) catch |e| {
            if (!quiet_failures) std.debug.print("the X11 tests need Xvfb (on PATH, or named by WGZ_XVFB), which could not be started: {s}\n", .{@errorName(e)});
            return error.XvfbUnavailable;
        };
        errdefer child.kill(io);
        var line: [16]u8 = undefined;
        var len: usize = 0;
        const fd = child.stdout.?.handle;
        while (std.mem.indexOfScalar(u8, line[0..len], '\n') == null) {
            var pfd = [_]linux.pollfd{.{ .fd = fd, .events = linux.POLL.IN }};
            const ready = linux.poll(&pfd, 1, 20_000);
            if (linux.errno(ready) != .SUCCESS or ready == 0) return error.XvfbNoDisplay;
            const got = linux.read(fd, line[len..].ptr, line.len - len);
            if (linux.errno(got) != .SUCCESS or got == 0 or len + got == line.len) return error.XvfbNoDisplay;
            len += got;
        }
        const number = try std.fmt.parseInt(u16, line[0..std.mem.indexOfScalar(u8, line[0..len], '\n').?], 10);
        var cookie_buf: [64]u8 = undefined;
        var self: Server = .{ .child = child, .number = number };
        self.name_len = (try std.fmt.bufPrint(&self.name_buf, ":{d}", .{number})).len;
        // The server prints the display once it listens, so this connects at once. With the connection held, `-terminate` cannot
        // fire before the caller's own clients have come and gone. It must finish the setup: the server counts no client before.
        const cookie = if (opts.auth_file) |f| firstCookie(f, &cookie_buf) else null;
        self.holder = x11.Conn.connect(std.heap.page_allocator, .{ .display = self.display(), .cookie = cookie orelse "", .authority_file = "/nonexistent/Xauthority" }) catch return error.XvfbNoDisplay;
        return self;
    }

    /// Closes the held connection, which lets `-terminate` end the server.
    pub fn release(self: *Server) void {
        if (self.holder) |*h| h.deinit();
        self.holder = null;
    }

    /// Stops the server (SIGTERM, so it removes its socket and lock file) and reaps it.
    pub fn stop(self: *Server) void {
        const io = std.testing.io;
        self.release();
        if (self.child.id) |pid| {
            _ = linux.kill(pid, .TERM);
            self.child.stdout.?.close(io);
            self.child.stdout = null;
            _ = self.child.wait(io) catch {};
        }
    }

    /// Kills the server at once, as a crash would; the sockets of its clients are closed.
    pub fn crash(self: *Server) void {
        self.release();
        self.child.kill(std.testing.io);
    }
};

/// Points `DISPLAY` at `server` until `restore`; tests run one at a time, so the environment is theirs.
pub fn useDisplay(server: *const Server) void {
    var z: [32]u8 = undefined;
    const s = std.fmt.bufPrintSentinel(&z, "{s}", .{server.display()}, 0) catch unreachable;
    _ = setenv("DISPLAY", s.ptr, 1);
}

/// Makes `DISPLAY` empty, which is as good as unset to wgz. (It is never `unsetenv`ed: the process's own `Environ` block, which
/// `std.process.spawn` reads, is the array libc edits in place when the variable was set at start, and an unset corrupts it.)
pub fn clearDisplay() void {
    _ = setenv("DISPLAY", "", 1);
}

/// Sets environment variable `name`.
pub fn setEnv(name: [*:0]const u8, value: [*:0]const u8) void {
    _ = setenv(name, value, 1);
}

/// Puts environment variable `name` back to `saved`; empty (as good as unset to wgz) when it was unset.
pub fn restoreEnv(name: [*:0]const u8, saved: ?[:0]const u8) void {
    setEnv(name, if (saved) |v| v.ptr else "");
}
