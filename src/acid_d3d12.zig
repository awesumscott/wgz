//! Dev check of the port's D3D12 backend before its whole acid run (`docs/design/d3d12-backend.md`, D8): the acid tiles whose
//! slices have landed, rendered on D3D12 on the GPU and on WARP with the debug layer on and compared with the references as
//! `acid_tests.zig` compares them. `zig build acid-d3d12` (Windows targets, through WSL interop). Today these are the core scene's
//! copy tiles (B4): a clear, a buffer-to-texture copy at an offset, and `writeTexture` then a texture-to-texture copy.
const std = @import("std");
const wgz = @import("wgz");

const acid = wgz.acid;
const Headless = wgz.headless;

/// How many tiles of the core scene, from its first, the landed slices draw.
const copy_tiles = 3;

/// Every message is printed; an error (the debug layer's errors and corruption among them) fails the run.
pub const std_options: std.Options = .{ .logFn = log };

var logged_errors: usize = 0;

fn log(comptime level: std.log.Level, comptime scope: @EnumLiteral(), comptime fmt: []const u8, args: anytype) void {
    if (level == .err) logged_errors += 1;
    std.debug.print("[" ++ @tagName(scope) ++ "] (" ++ @tagName(level) ++ "): " ++ fmt ++ "\n", args);
}

pub fn main(init: std.process.Init) !void {
    _ = init;
    const core = &acid.scenes[0];
    const scene: acid.Scene = .{ .name = core.name, .tiles = core.tiles[0..copy_tiles] };
    var want: [acid.max_image_bytes]u8 = undefined;
    _ = try acid.loadReference(core, &want);
    var failures: usize = 0;
    for ([_]bool{ false, true }) |warp| {
        var h: Headless = undefined;
        try h.init(.{ .backend = .d3d12, .software = warp });
        defer h.deinit();
        const rendered = try acid.render(h.device, h.queue, &scene);
        defer rendered.deinit();
        const len = scene.byteSize();
        try rendered.readback.mapBlocking(h.device, .{ .read = true }, 0, len);
        const got = rendered.readback.mappedRange(u8, 0, len) orelse return error.MapFailed;
        for (0..scene.tiles.len) |i| {
            var line: [256]u8 = undefined;
            const rep = acid.reportTile(&line, &scene, i, got, &want);
            std.debug.print("{s} on {s}\n", .{ rep.text, h.info.name() });
            if (!rep.ok) failures += 1;
        }
        rendered.readback.unmap();
        if (h.error_count != 0) {
            std.debug.print("acid-d3d12: device error: {s}\n", .{h.lastError()});
            failures += 1;
        }
    }
    if (failures != 0 or logged_errors != 0) return error.TilesFailed;
}
