//! `zig build acid-baseline`: renders every acid scene on wgpu-native over the software adapter (lavapipe) and writes the
//! reference PNGs. Never part of a test run; the result is reviewed by eye and checked in.
//! Usage: acid_baseline <output dir>
const std = @import("std");
const wgz = @import("wgz");

comptime {
    // The references are wgpu-native's; build.zig gives this tool its own wgpu-native module whatever `-Dgpu-impl` says.
    if (wgz.gpu.impl != .wgpu_native) @compileError("acid-baseline writes references from wgpu-native only");
}

/// Entry point.
pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len != 2) {
        std.debug.print("usage: acid_baseline <output dir>\n", .{});
        return error.Usage;
    }
    var h: wgz.headless = undefined;
    try h.init(.{ .software = true });
    defer h.deinit();
    std.debug.print("acid-baseline: {s} ({s})\n", .{ h.info.name(), @tagName(h.info.backend) });
    if (h.info.backend != .vulkan or std.mem.indexOf(u8, h.info.name(), "llvmpipe") == null) {
        std.debug.print("acid-baseline: refusing to write references from anything but wgpu-native on lavapipe\n", .{});
        return error.WrongAdapter;
    }
    var pixels: [wgz.acid.max_image_bytes]u8 = undefined;
    for (&wgz.acid.scenes) |*scene| {
        try wgz.acid_native.readScene(&h, scene, &pixels);
        var name: [64]u8 = undefined;
        try wgz.acid_native.writePng(init.io, init.gpa, args[1], try std.fmt.bufPrint(&name, "{s}.png", .{scene.name}), scene, &pixels);
        if (h.error_count != 0) {
            std.debug.print("acid-baseline: device error rendering {s}: {s}\n", .{ scene.name, h.lastError() });
            return error.DeviceError;
        }
        std.debug.print("acid-baseline: wrote {s}/{s}.png\n", .{ args[1], scene.name });
    }
}
