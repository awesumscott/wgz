//! Native side of the acid scenes (see `acid.zig`): render on a `Headless` device, block on the readback, write the PNG.
//! Used by the tests and by the `acid-baseline` build step.
const std = @import("std");
const acid = @import("acid.zig");
const png = @import("png.zig");
const Headless = @import("headless.zig");

/// Renders `scene` on `h` and copies its image (`scene.byteSize()` bytes, `acid.row_bytes` per row) into `out`.
pub fn readScene(h: *Headless, scene: *const acid.Scene, out: []u8) !void {
    return readSceneWith(h, scene, out, true);
}

/// As `readScene`, through `acid.renderWith`: with `use_features` false every tile takes its fallback.
pub fn readSceneWith(h: *Headless, scene: *const acid.Scene, out: []u8, use_features: bool) !void {
    const rendered = try acid.renderWith(h.device, h.queue, scene, use_features);
    defer rendered.deinit();
    const size = scene.byteSize();
    try rendered.readback.mapBlocking(h.device, .{ .read = true }, 0, size);
    defer rendered.readback.unmap();
    const mapped = rendered.readback.mappedRange(u8, 0, size) orelse return error.MapFailed;
    @memcpy(out[0..size], mapped);
}

/// Writes `pixels` (a scene image) as `<dir>/<file_name>` (a PNG), creating `dir` first.
pub fn writePng(io: std.Io, alloc: std.mem.Allocator, dir: []const u8, file_name: []const u8, scene: *const acid.Scene, pixels: []const u8) !void {
    const bytes = try png.encode(alloc, acid.width, scene.height(), pixels[0..scene.byteSize()]);
    defer alloc.free(bytes);
    const cwd = std.Io.Dir.cwd();
    try cwd.createDirPath(io, dir);
    const path = try std.Io.Dir.path.join(alloc, &.{ dir, file_name });
    defer alloc.free(path);
    try cwd.writeFile(io, .{ .sub_path = path, .data = bytes });
}
