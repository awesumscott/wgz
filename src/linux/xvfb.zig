//! Test support: each test starts an Xvfb of its own, on a display number chosen here (`pickDisplay`, from `first_display` up, a
//! retry on the next number when another server took it first). Never `-displayfd`: under WSLg `/tmp/.X11-unix/X0` is the
//! desktop's server and has no `/tmp/.X0-lock`, so Xvfb would take 0 on its abstract socket, which clients try before the file
//! one, and the user's own X clients would land in the test's server. The server listens on its abstract socket only
//! (`-nolisten unix`): `/tmp/.X11-unix` is read-only under WSLg. Xvfb is a gate prerequisite like `python3`: it is found on `PATH`
//! or named by `WGZ_XVFB`, and without it the tests that need it fail, naming it; they never skip.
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

/// Test displays start here, well above what a desktop session or WSLg uses.
pub const first_display: u16 = 90;

/// Whether `path` exists.
fn exists(path: []const u8) bool {
    var z: [std.fs.max_path_bytes:0]u8 = undefined;
    if (path.len >= z.len) return true; // unknowable: treat as taken
    @memcpy(z[0..path.len], path);
    z[path.len] = 0;
    return linux.errno(linux.access(&z, linux.F_OK)) == .SUCCESS;
}

/// The first display number from `start` that no X server of anyone else's is on: `<tmp>/.X<n>-lock` is absent or names a
/// process that is gone (Xvfb takes such a lock over), `<tmp>/.X11-unix/X<n>` does not exist, and the abstract socket
/// `@/tmp/.X11-unix/X<n>` is not in `net_unix` (the text of `/proc/net/unix`). Null when none of 200 numbers is free.
pub fn pickDisplay(tmp: []const u8, net_unix: []const u8, start: u16) ?u16 {
    var n: u32 = start;
    while (n < @as(u32, start) + 200 and n <= std.math.maxInt(u16)) : (n += 1) {
        var buf: [std.fs.max_path_bytes]u8 = undefined;
        const lock = std.fmt.bufPrint(&buf, "{s}/.X{d}-lock", .{ tmp, n }) catch return null;
        if (lockHeld(lock)) continue;
        const sock = std.fmt.bufPrint(&buf, "{s}/.X11-unix/X{d}", .{ tmp, n }) catch return null;
        if (exists(sock)) continue;
        const abstract = std.fmt.bufPrint(&buf, "@/tmp/.X11-unix/X{d}", .{n}) catch return null;
        if (abstractBound(net_unix, abstract)) continue;
        return @intCast(n);
    }
    return null;
}

/// Whether a line of `net_unix` ends with `name`, so X9 does not match X90.
fn abstractBound(net_unix: []const u8, name: []const u8) bool {
    var at: usize = 0;
    while (std.mem.indexOfPos(u8, net_unix, at, name)) |i| {
        const end = i + name.len;
        if (end == net_unix.len or net_unix[end] == '\n') return true;
        at = end;
    }
    return false;
}

/// The text of `/proc/net/unix` (up to 1 MiB; empty when unreadable).
fn readNetUnix(alloc: std.mem.Allocator) []const u8 {
    const rc = linux.open("/proc/net/unix", .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0);
    if (linux.errno(rc) != .SUCCESS) return "";
    const fd: i32 = @intCast(rc);
    defer _ = linux.close(fd);
    const buf = alloc.alloc(u8, 1 << 20) catch return "";
    var len: usize = 0;
    while (len < buf.len) {
        const got = linux.read(fd, buf[len..].ptr, buf.len - len);
        if (linux.errno(got) != .SUCCESS or got == 0) break;
        len += got;
    }
    return buf[0..len];
}

/// Whether the lock file at `path` holds its display: it exists and does not name a process that is gone (an unreadable or
/// half-written one holds it).
fn lockHeld(path: []const u8) bool {
    if (!exists(path)) return false;
    const pid = readPid(path) orelse return true;
    return linux.errno(linux.kill(pid, @fromBackingInt(@intCast(0)))) != .SRCH;
}

/// The process id in the lock file of display `n`, or null.
fn lockPid(n: u16) ?i32 {
    var path: [40]u8 = undefined;
    return readPid(std.fmt.bufPrint(&path, "/tmp/.X{d}-lock", .{n}) catch return null);
}

/// The process id written in the lock file at `path`, or null.
fn readPid(path: []const u8) ?i32 {
    var z: [std.fs.max_path_bytes:0]u8 = undefined;
    if (path.len >= z.len) return null;
    @memcpy(z[0..path.len], path);
    z[path.len] = 0;
    const rc = linux.open(&z, .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0);
    if (linux.errno(rc) != .SUCCESS) return null;
    const fd: i32 = @intCast(rc);
    defer _ = linux.close(fd);
    var buf: [24]u8 = undefined;
    const got = linux.read(fd, &buf, buf.len);
    if (linux.errno(got) != .SUCCESS) return null;
    return std.fmt.parseInt(i32, std.mem.trim(u8, buf[0..got], " \n"), 10) catch null;
}

/// The cookie of the first `MIT-MAGIC-COOKIE-1` record of authority file `path`, copied into `buf`.
pub fn firstCookie(path: []const u8, buf: *[64]u8) ?[]const u8 {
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

    /// Starts Xvfb on a free display number and waits until it serves.
    pub fn start(opts: Options) !Server {
        var exe: []const u8 = "Xvfb";
        if (std.c.getenv("WGZ_XVFB")) |p| if (p[0] != 0) {
            exe = std.mem.span(p);
        };
        var argv: [24][]const u8 = undefined;
        var n: usize = 0;
        for ([_][]const u8{ exe, "", "-screen", "0", "1024x768x24", "-terminate", "-nolisten", "unix" }) |a| {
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
        var cookie_buf: [64]u8 = undefined;
        const cookie = if (opts.auth_file) |f| firstCookie(f, &cookie_buf) else null;
        var self: Server = .{ .child = undefined, .number = 0 };
        var from: u16 = first_display + @as(u16, @intCast(@mod(linux.getpid(), 100)));
        var attempt: u32 = 0;
        while (true) : (attempt += 1) {
            if (attempt == 8) return error.XvfbNoDisplay;
            const net = readNetUnix(std.heap.page_allocator);
            const number = pickDisplay("/tmp", net, from);
            if (net.len > 0) std.heap.page_allocator.free(net);
            self.number = number orelse return error.XvfbNoDisplay;
            from = self.number +| 1;
            self.name_len = (try std.fmt.bufPrint(&self.name_buf, ":{d}", .{self.number})).len;
            argv[1] = self.display();
            self.child = std.process.spawn(io, .{ .argv = argv[0..n], .stdin = .ignore, .stdout = .ignore, .stderr = .ignore }) catch |e| {
                if (!quiet_failures) std.debug.print("the X11 tests need Xvfb (on PATH, or named by WGZ_XVFB), which could not be started: {s}\n", .{@errorName(e)});
                return error.XvfbUnavailable;
            };
            // Up when the lock file of the number holds the child's pid (so the number is ours: a server that lost the race for
            // it exits instead) and a client can connect and finish the setup. That client is kept: with it held, `-terminate`
            // cannot fire before the caller's own clients have come and gone.
            var waited: u32 = 0;
            const up = while (waited < 1000) : (waited += 1) {
                var status: i32 = 0;
                if (linux.waitpid(self.child.id.?, &status, linux.W.NOHANG) != 0) {
                    self.child.id = null; // gone: the number was taken meanwhile, or the program is no server
                    break false;
                }
                if (lockPid(self.number) == self.child.id.?) {
                    if (x11.Conn.connect(std.heap.page_allocator, .{ .display = self.display(), .cookie = cookie orelse "", .authority_file = "/nonexistent/Xauthority" })) |c| {
                        self.holder = c;
                        break true;
                    } else |_| {}
                }
                io.sleep(.fromMilliseconds(20), .awake) catch {};
            } else false;
            if (up) break;
            if (self.child.id != null) self.child.kill(io);
        }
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
