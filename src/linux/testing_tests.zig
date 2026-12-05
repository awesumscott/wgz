//! Tests of the X11 test support: that a server never outlives its test.
const std = @import("std");
const linux = std.os.linux;
const xt = @import("testing.zig");
const xvfb = @import("xvfb.zig");
const x11 = @import("x11.zig");
const T = std.testing;

/// Whether process `pid` is running (a zombie is not: it only waits to be reaped).
fn alive(pid: i32) bool {
    var path: [32:0]u8 = undefined;
    _ = std.fmt.bufPrintSentinel(&path, "/proc/{d}/stat", .{pid}, 0) catch unreachable;
    const rc = linux.open(&path, .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0);
    if (linux.errno(rc) != .SUCCESS) return false;
    const fd: i32 = @intCast(rc);
    defer _ = linux.close(fd);
    var buf: [256]u8 = undefined;
    const n = linux.read(fd, &buf, buf.len);
    if (linux.errno(n) != .SUCCESS) return false;
    const close = std.mem.lastIndexOfScalar(u8, buf[0..n], ')') orelse return false;
    return close + 2 < n and buf[close + 2] != 'Z';
}

/// Waits for `pid` to end, woken by its exit (a pidfd), at most 60 s.
fn endsSoon(pid: i32) bool {
    const rc = linux.pidfd_open(pid, 0);
    if (linux.errno(rc) == .SRCH) return true; // already gone and reaped
    if (linux.errno(rc) != .SUCCESS) return false;
    const fd: i32 = @intCast(rc);
    defer _ = linux.close(fd);
    var pfd = [_]linux.pollfd{.{ .fd = fd, .events = linux.POLL.IN, .revents = 0 }};
    while (true) {
        const n = linux.poll(&pfd, 1, 60_000);
        if (linux.errno(n) == .INTR) continue;
        return linux.errno(n) == .SUCCESS and n == 1 and !alive(pid);
    }
}

test "xvfb: the server ends when its held connection closes, with no other client" {
    var srv = try xt.Server.start(.{});
    defer srv.stop();
    const pid = srv.child.id.?;
    try T.expect(alive(pid));
    srv.release();
    try T.expect(endsSoon(pid));
}

test "xvfb: a process that dies without stopping its server leaves none behind" {
    var fds: [2]i32 = undefined;
    try T.expectEqual(.SUCCESS, linux.errno(linux.pipe2(&fds, .{ .CLOEXEC = true })));
    defer _ = linux.close(fds[0]);
    const child = linux.fork();
    try T.expectEqual(.SUCCESS, linux.errno(child));
    if (child == 0) {
        // The test process after a panic: the server is started and nothing stops it.
        const srv = xt.Server.start(.{}) catch linux.exit_group(2);
        const pid: i32 = srv.child.id.?;
        _ = linux.write(fds[1], std.mem.asBytes(&pid), @sizeOf(i32));
        linux.exit_group(0);
    }
    _ = linux.close(fds[1]);
    var pid: i32 = 0;
    try T.expectEqual(@as(usize, @sizeOf(i32)), linux.read(fds[0], std.mem.asBytes(&pid), @sizeOf(i32)));
    var status: i32 = 0;
    _ = linux.waitpid(@intCast(child), &status, 0);
    try T.expect(pid > 0);
    try T.expect(endsSoon(pid));
}

test "rig: a server without XTEST is an error, which leaves no DISPLAY pointing at it and XAUTHORITY as it was" {
    var before: [128]u8 = undefined;
    const saved = if (std.c.getenv("XAUTHORITY")) |d| std.fmt.bufPrint(&before, "{s}", .{std.mem.span(d)}) catch unreachable else "";
    try T.expectError(error.XvfbNoXtest, xt.Rig.start(.{ .args = &.{ "-extension", "XTEST" } }));
    try T.expectEqualStrings("", std.mem.span(std.c.getenv("DISPLAY") orelse ""));
    try T.expectEqualStrings(saved, std.mem.span(std.c.getenv("XAUTHORITY") orelse ""));
}

test "xvfb: the display number skips a lock file, a socket file and a bound abstract socket, and starts high" {
    const io = T.io;
    var tmp = T.tmpDir(.{});
    defer tmp.cleanup();
    var dir_buf: [std.fs.max_path_bytes]u8 = undefined;
    const dir = dir_buf[0..try tmp.dir.realPath(io, &dir_buf)];
    try tmp.dir.createDir(io, ".X11-unix", .default_dir);
    try T.expectEqual(@as(?u16, 0), xvfb.pickDisplay(dir, "", 0)); // nothing there: the first is free
    try tmp.dir.writeFile(io, .{ .sub_path = ".X11-unix/X0", .data = "" }); // WSLg: a socket and no lock
    try tmp.dir.writeFile(io, .{ .sub_path = ".X1-lock", .data = "" }); // a server that left a lock and no socket
    try tmp.dir.writeFile(io, .{ .sub_path = ".X11-unix/X2", .data = "" });
    try T.expectEqual(@as(?u16, 3), xvfb.pickDisplay(dir, "", 0));
    // An abstract socket in /proc/net/unix's text, mid-file and at its end; X30 is not X3.
    const table = "Num RefCount Protocol\n0000: 2 0 00010000 0001 01 1 @/tmp/.X11-unix/X3\n0001: 2 0 00010000 0001 01 2 @/tmp/.X11-unix/X30\n";
    try T.expectEqual(@as(?u16, 4), xvfb.pickDisplay(dir, table, 0));
    try T.expectEqual(@as(?u16, 3), xvfb.pickDisplay(dir, "x @/tmp/.X11-unix/X30", 3));
    try T.expectEqual(@as(?u16, 4), xvfb.pickDisplay(dir, "x @/tmp/.X11-unix/X3", 3));
    try T.expectEqual(@as(?u16, 65535), xvfb.pickDisplay(dir, "", 65535));
    try tmp.dir.writeFile(io, .{ .sub_path = ".X65535-lock", .data = "" });
    try T.expectEqual(@as(?u16, null), xvfb.pickDisplay(dir, "", 65535)); // none free before the numbers end
    try T.expect(xvfb.first_display >= 90);
}

test "xvfb: a lock file naming a process that is gone does not hold its number, as Xvfb itself takes it over" {
    const io = T.io;
    var tmp = T.tmpDir(.{});
    defer tmp.cleanup();
    var dir_buf: [std.fs.max_path_bytes]u8 = undefined;
    const dir = dir_buf[0..try tmp.dir.realPath(io, &dir_buf)];
    try tmp.dir.createDir(io, ".X11-unix", .default_dir);
    var live: [16]u8 = undefined;
    try tmp.dir.writeFile(io, .{ .sub_path = ".X0-lock", .data = try std.fmt.bufPrint(&live, "{d:>10}\n", .{linux.getpid()}) });
    try tmp.dir.writeFile(io, .{ .sub_path = ".X1-lock", .data = "garbage\n" }); // unreadable: still taken
    try tmp.dir.writeFile(io, .{ .sub_path = ".X2-lock", .data = "2147483646\n" }); // above any pid_max: gone
    try T.expectEqual(@as(?u16, 2), xvfb.pickDisplay(dir, "", 0));
}

test "xvfb: the held connection's cookie is the first MIT-MAGIC-COOKIE-1 record, and none when there is none" {
    const io = T.io;
    var tmp = T.tmpDir(.{});
    defer tmp.cleanup();
    var dir_buf: [std.fs.max_path_bytes]u8 = undefined;
    const dir = dir_buf[0..try tmp.dir.realPath(io, &dir_buf)];
    var path_buf: [std.fs.max_path_bytes]u8 = undefined;
    const path = try std.fmt.bufPrint(&path_buf, "{s}/auth", .{dir});
    var cookie: [64]u8 = undefined;
    try T.expectEqual(@as(?[]const u8, null), xvfb.firstCookie(path, &cookie)); // no file
    try tmp.dir.writeFile(io, .{ .sub_path = "auth", .data = "" });
    try T.expectEqual(@as(?[]const u8, null), xvfb.firstCookie(path, &cookie)); // no record
    var rec: [64]u8 = undefined;
    var w: std.Io.Writer = .fixed(&rec);
    try x11.writeAuthEntry(&w, .{ .family = x11.family.wild, .address = "", .number = "", .name = "MIT-MAGIC-COOKIE-1", .data = "abcd" });
    try tmp.dir.writeFile(io, .{ .sub_path = "auth", .data = w.buffered() });
    try T.expectEqualStrings("abcd", xvfb.firstCookie(path, &cookie).?);
}

test "xvfb: the server took a number above the desktop's, and a second one gets another" {
    var a = try xt.Server.start(.{});
    defer a.stop();
    var b = try xt.Server.start(.{});
    defer b.stop();
    try T.expect(a.number >= xvfb.first_display);
    try T.expect(a.number != b.number);
}

test "rig: too many extra arguments are refused" {
    const many: [20][]const u8 = @splat("-ac");
    try T.expectError(error.TooManyArguments, xt.Server.start(.{ .args = &many }));
}

test "rig: pixels of a window, its geometry and its atoms read back" {
    const rig = try xt.Rig.start(.{});
    defer rig.stop();
    const id = try rig.poke.allocId();
    try rig.poke.createWindow(.{ .id = id, .parent = rig.poke.setup.root, .width = 8, .height = 4, .attrs = .{ .background_pixel = 0x336699 } });
    try rig.poke.mapWindow(id);
    try rig.poke.sync();
    const g = try rig.geometry(id);
    try T.expectEqual(@as(u16, 8), g.width);
    const px = try rig.getImage(id, 0, 0, 8, 4);
    defer T.allocator.free(px);
    try T.expectEqual(@as(usize, 8 * 4 * 4), px.len);
    try T.expectEqualSlices(u8, &.{ 0x99, 0x66, 0x33 }, px[0..3]);
    try T.expectEqual(try rig.atom("WM_PROTOCOLS"), try rig.atom("WM_PROTOCOLS"));
}

test "rig: setxkbmap refuses more arguments than it has room for" {
    const rig = try xt.Rig.start(.{});
    defer rig.stop();
    const many: [6][]const u8 = @splat("-v");
    try T.expectError(error.TooManyArguments, rig.setxkbmap(&many));
}
