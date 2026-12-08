//! Tests of `wheel.zig`: the `kdeglobals` parser and the lookup over config directories (fake files in temporary directories).
const std = @import("std");
const wheel = @import("wheel.zig");
const T = std.testing;

test "kdeglobals: WheelScrollLines in [KDE] is read, the last assignment wins, spacing and comments are tolerated" {
    try T.expectEqual(@as(?u32, 7), wheel.parseKdeglobals("[General]\nfoo=1\n[KDE]\nWheelScrollLines=7\n"));
    try T.expectEqual(@as(?u32, 5), wheel.parseKdeglobals("[KDE]\r\n# c\r\n WheelScrollLines = 9 \r\nWheelScrollLines=5\r\n"));
    try T.expectEqual(@as(?u32, 0), wheel.parseKdeglobals("[KDE]\nWheelScrollLines=0"));
    try T.expectEqual(@as(?u32, 1000), wheel.parseKdeglobals("[KDE]\nWheelScrollLines=1000"));
}

test "kdeglobals: missing, wrong group, malformed and out-of-range values are null" {
    try T.expectEqual(@as(?u32, null), wheel.parseKdeglobals(""));
    try T.expectEqual(@as(?u32, null), wheel.parseKdeglobals("[KDE]\nOther=3\n"));
    try T.expectEqual(@as(?u32, null), wheel.parseKdeglobals("[General]\nWheelScrollLines=4\n"));
    try T.expectEqual(@as(?u32, null), wheel.parseKdeglobals("WheelScrollLines=4\n[KDE]\n"));
    try T.expectEqual(@as(?u32, null), wheel.parseKdeglobals("[KDE]\nWheelScrollLines=abc\n"));
    try T.expectEqual(@as(?u32, null), wheel.parseKdeglobals("[KDE]\nWheelScrollLines=\n"));
    try T.expectEqual(@as(?u32, null), wheel.parseKdeglobals("[KDE]\nWheelScrollLines=-2\n"));
    try T.expectEqual(@as(?u32, null), wheel.parseKdeglobals("[KDE]\nWheelScrollLines=1001\n"));
    try T.expectEqual(@as(?u32, null), wheel.parseKdeglobals("[KDE]\nWheelScrollLines=99999999999999\n"));
    try T.expectEqual(@as(?u32, null), wheel.parseKdeglobals("[KDE]\nWheelScrollLines=8\nWheelScrollLines=oops\n"));
    try T.expectEqual(@as(?u32, null), wheel.parseKdeglobals("[KDE]\nWheelScrollLines 8\n"));
}

fn writeCfg(tmp: *std.testing.TmpDir, sub: []const u8, text: []const u8) !void {
    try tmp.dir.createDirPath(T.io, sub);
    var d = try tmp.dir.openDir(T.io, sub, .{});
    defer d.close(T.io);
    try d.writeFile(T.io, .{ .sub_path = "kdeglobals", .data = text });
}

fn absPath(tmp: *std.testing.TmpDir, sub: []const u8, buf: []u8) ![]const u8 {
    var d = try tmp.dir.openDir(T.io, sub, .{});
    defer d.close(T.io);
    const n = try d.realPath(T.io, buf);
    return buf[0..n];
}

test "readDirs: the first directory with a valid value wins; none is the default 3 and 3" {
    var tmp = T.tmpDir(.{});
    defer tmp.cleanup();
    try writeCfg(&tmp, "a", "[KDE]\nWheelScrollLines=bad\n");
    try writeCfg(&tmp, "b", "[KDE]\nWheelScrollLines=6\n");
    try writeCfg(&tmp, "c", "[KDE]\nWheelScrollLines=9\n");
    var ba: [std.fs.max_path_bytes]u8 = undefined;
    var bb: [std.fs.max_path_bytes]u8 = undefined;
    var bc: [std.fs.max_path_bytes]u8 = undefined;
    const a = try absPath(&tmp, "a", &ba);
    const b = try absPath(&tmp, "b", &bb);
    const c = try absPath(&tmp, "c", &bc);
    try T.expectEqual(wheel.Wheel{ .lines = 6, .chars = 3 }, wheel.readDirs(T.allocator, &.{ a, b, c }));
    try T.expectEqual(wheel.Wheel{ .lines = 9, .chars = 3 }, wheel.readDirs(T.allocator, &.{ "/nonexistent/dir", c }));
    try T.expectEqual(wheel.Wheel{}, wheel.readDirs(T.allocator, &.{ a, "/nonexistent/dir" }));
    try T.expectEqual(wheel.Wheel{}, wheel.readDirs(T.allocator, &.{}));
}
