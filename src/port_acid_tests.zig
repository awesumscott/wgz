//! TEMPORARY (slice c1 of `docs/design/vulkan-backend.md`; slice c4 deletes this file for the real acid tests): renders only the
//! acid `core` tiles that need no shader (`clear`, `buffer_to_texture`, `write_texture`) on the Zig port and compares each to the
//! checked-in reference with `acid.compareTile`, the same comparator and tolerances the full scene run will use.
const std = @import("std");
const acid = @import("acid.zig");
const gpu = @import("gpu.zig");
const native = @import("acid_native.zig");
const Headless = @import("headless.zig");

/// How many leading tiles of the `core` scene need no shader.
const shaderless_tiles = 3;

test "port (temporary): the clear, buffer_to_texture and write_texture acid tiles match their references" {
    if (gpu.impl != .port) return error.SkipZigTest;
    const core = &acid.scenes[0];
    try std.testing.expectEqualStrings("core", core.name);
    try std.testing.expectEqualStrings("clear", core.tiles[0].name);
    try std.testing.expectEqualStrings("buffer_to_texture", core.tiles[1].name);
    try std.testing.expectEqualStrings("write_texture", core.tiles[2].name);
    // The first row of the scene, cut to the tiles that run: a scene of its own, compared against the first row of the reference.
    const scene: acid.Scene = .{ .name = core.name, .tiles = core.tiles[0..shaderless_tiles] };

    var h: Headless = undefined;
    try h.init(.{});
    defer h.deinit();
    var got: [acid.max_image_bytes]u8 = undefined;
    var want: [acid.max_image_bytes]u8 = undefined;
    try native.readScene(&h, &scene, &got);
    _ = try acid.loadReference(core, &want);

    var failures: usize = 0;
    for (0..shaderless_tiles) |i| {
        var line: [256]u8 = undefined;
        const rep = acid.reportTile(&line, &scene, i, &got, &want);
        std.debug.print("{s}\n", .{rep.text});
        if (!rep.ok) failures += 1;
    }
    if (h.error_count != 0) std.debug.print("acid (port): device error: {s}\n", .{h.lastError()});
    try std.testing.expectEqual(@as(usize, 0), h.error_count);
    try std.testing.expectEqual(@as(usize, 0), failures);
}
