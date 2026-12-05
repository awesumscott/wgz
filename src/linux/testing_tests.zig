//! Tests of the X11 test support: that a server never outlives its test.
const std = @import("std");
const linux = std.os.linux;
const xt = @import("testing.zig");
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

/// Waits up to 10 s for `pid` to end.
fn endsSoon(pid: i32) bool {
    for (0..200) |_| {
        if (!alive(pid)) return true;
        _ = linux.nanosleep(&.{ .sec = 0, .nsec = 50_000_000 }, null);
    }
    return false;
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
