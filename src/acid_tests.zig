//! Native acid run: every scene rendered on the test device, compared tile by tile to the checked-in reference (wgpu-native
//! on lavapipe) and written as a PNG to look at. Failures name the tile and the target.
const std = @import("std");
const builtin = @import("builtin");
const acid = @import("acid.zig");
const native = @import("acid_native.zig");
const gpu = @import("gpu.zig");
const Headless = @import("headless.zig");

/// Where each run writes `<scene>-<target>.png` (under the gitignored `zig-out/`).
const out_dir = "zig-out/acid";

fn runTarget(opts: Headless.Options) !void {
    var h: Headless = undefined;
    try h.init(opts);
    defer h.deinit();
    var label_buf: [64]u8 = undefined;
    const label = try std.fmt.bufPrint(&label_buf, "{s}-{s}", .{ @tagName(builtin.target.os.tag), @tagName(h.info.backend) });

    var got: [acid.max_image_bytes]u8 = undefined;
    var want: [acid.max_image_bytes]u8 = undefined;
    var failures: usize = 0;
    for (&acid.scenes) |*scene| {
        try native.readScene(&h, scene, &got);
        const info = try acid.loadReference(scene, &want);
        try std.testing.expectEqual(scene.height(), info.height);

        var name_buf: [96]u8 = undefined;
        try native.writePng(std.testing.io, std.testing.allocator, out_dir, try std.fmt.bufPrint(&name_buf, "{s}-{s}.png", .{ scene.name, label }), scene, &got);

        for (0..scene.tiles.len) |i| {
            var line: [256]u8 = undefined;
            const rep = acid.reportTile(&line, scene, i, &got, &want);
            if (!rep.ok) {
                failures += 1;
                std.debug.print("{s} on {s} ({s})\n", .{ rep.text, label, h.info.name() });
            }
        }
    }
    if (h.error_count != 0) std.debug.print("acid: device error: {s}\n", .{h.lastError()});
    try std.testing.expectEqual(@as(usize, 0), h.error_count);
    try std.testing.expectEqual(@as(usize, 0), failures);
}

test "acid: a creation failure at any point fails render cleanly and leaks nothing" {
    const fault = gpu.fault;
    fault.reset();
    defer fault.reset();
    var h: Headless = undefined;
    try h.init(.{});
    defer h.deinit();
    const live = fault.live();
    for (&acid.scenes) |*scene| {
        var k: u64 = 0;
        while (true) : (k += 1) {
            fault.reset();
            fault.failAfter(k);
            if (acid.render(h.device, h.queue, scene)) |r| {
                r.deinit();
                try std.testing.expect(!fault.injected());
                break;
            } else |e| {
                try std.testing.expectEqual(error.CreateFailed, e);
                try std.testing.expect(fault.injected());
            }
            try std.testing.expectEqual(live, fault.live());
        }
        try std.testing.expectEqual(live, fault.live());
    }
}

test "acid scenes match the references on this target" {
    try runTarget(.{});
}

test "acid scenes match the references on Vulkan (Windows only; wgpu-native's default there is D3D12)" {
    if (builtin.target.os.tag != .windows) return error.SkipZigTest;
    try runTarget(.{ .backend = .vulkan });
}
