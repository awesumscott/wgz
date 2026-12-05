//! TEMPORARY (slice c4 of `docs/design/vulkan-backend.md` deletes this file for the real acid tests): renders the acid tiles that
//! need no depth, stencil, multisampling or texture sampling on the Zig port (the `core` scene's `clear`, `buffer_to_texture`,
//! `write_texture`, `compute` and `scissor`, and the whole `blend` scene) and compares each to the checked-in reference with
//! `acid.compareTile`, the same comparator and tolerances the full scene run will use.
const std = @import("std");
const acid = @import("acid.zig");
const gpu = @import("gpu.zig");
const native = @import("acid_native.zig");
const Headless = @import("headless.zig");

/// What a tile of a slice that has not landed records: nothing, so its cell is left out of the comparison.
fn notYet(_: *acid.Recorder) acid.Error!void {}

/// The `core` scene as far as the port goes: the tiles of slice c3 (`msaa`, `reversed_z`, `stencil`) are replaced by nothing, so every
/// other tile keeps its cell. Returns the indices that run.
const core_tiles = blk: {
    const core = &acid.scenes[0];
    var tiles: [8]acid.Tile = undefined;
    for (&tiles, core.tiles[0..8]) |*out, tile| out.* = tile;
    for ([_]usize{ 4, 5, 6 }) |i| tiles[i].record = notYet;
    break :blk tiles;
};
const core_run = [_]usize{ 0, 1, 2, 3, 7 };

/// Renders `scene` on the port and compares the tiles `run` names with the reference of the scene `named`.
fn expectTiles(scene: *const acid.Scene, named: *const acid.Scene, run: []const usize) !void {
    var h: Headless = undefined;
    try h.init(.{});
    defer h.deinit();
    var got: [acid.max_image_bytes]u8 = undefined;
    var want: [acid.max_image_bytes]u8 = undefined;
    try native.readScene(&h, scene, &got);
    _ = try acid.loadReference(named, &want);

    var failures: usize = 0;
    for (run) |i| {
        var line: [256]u8 = undefined;
        const rep = acid.reportTile(&line, scene, i, &got, &want);
        std.debug.print("{s}\n", .{rep.text});
        if (!rep.ok) failures += 1;
    }
    if (h.error_count != 0) std.debug.print("acid (port): device error: {s}\n", .{h.lastError()});
    try std.testing.expectEqual(@as(usize, 0), h.error_count);
    try std.testing.expectEqual(@as(usize, 0), failures);
}

test "port (temporary): the clear, buffer_to_texture, write_texture, compute and scissor acid tiles match their references" {
    if (gpu.impl != .port) return error.SkipZigTest;
    const core = &acid.scenes[0];
    try std.testing.expectEqualStrings("core", core.name);
    try std.testing.expectEqualStrings("clear", core.tiles[0].name);
    try std.testing.expectEqualStrings("compute", core.tiles[3].name);
    try std.testing.expectEqualStrings("scissor", core.tiles[7].name);
    const scene: acid.Scene = .{ .name = core.name, .tiles = &core_tiles };
    try expectTiles(&scene, core, &core_run);
}

test "port (temporary): the blend scene's tiles match their references" {
    if (gpu.impl != .port) return error.SkipZigTest;
    const blend = &acid.scenes[1];
    try std.testing.expectEqualStrings("blend", blend.name);
    var all: [8]usize = undefined;
    for (&all, 0..) |*i, n| i.* = n;
    try expectTiles(blend, blend, all[0..blend.tiles.len]);
}
