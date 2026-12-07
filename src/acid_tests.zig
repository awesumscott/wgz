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
    try h.init(.{ .optional_features = &acid.optional_features });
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

/// The tile of `acid.scenes` named `name`.
fn sceneTile(comptime name: []const u8) acid.Tile {
    inline for (acid.scenes) |scene| {
        inline for (scene.tiles) |tile| if (comptime std.mem.eql(u8, tile.name, name)) return tile;
    }
    @compileError("no acid tile " ++ name);
}

test "acid: r8_storage writes its texture with a compute shader on a device with texture-formats-tier1 (the port's fake driver)" {
    if (gpu.impl != .port) return error.SkipZigTest;
    const wgz_port = @import("wgz_port");
    const instance: gpu.Instance = .{ .handle = (try wgz_port.testing.fakeInstance()).? };
    gpu.fault.made(); // `Headless.deinit` drops it like an instance of its own
    var h: Headless = undefined;
    try h.init(.{ .instance = instance, .backend = .vulkan, .software = false, .required_features = &.{.texture_formats_tier1} });
    defer h.deinit();
    const scene: acid.Scene = .{ .name = "tier1", .tiles = &.{sceneTile("r8_storage")} };
    var got: [acid.max_image_bytes]u8 = undefined;
    try native.readScene(&h, &scene, &got);
    try std.testing.expectEqual(@as(usize, 0), h.error_count);
}

test "acid scenes match the references on this target" {
    try runTarget(.{ .optional_features = &acid.optional_features });
}

test "acid scenes match the references on Vulkan (wgpu-native on Windows, whose default there is D3D12; each port leg has its own adapter)" {
    if (builtin.target.os.tag != .windows or gpu.impl == .port) return error.SkipZigTest;
    try runTarget(.{ .backend = .vulkan, .optional_features = &acid.optional_features });
}

test "differential: every acid scene renders the same through Vulkan and through D3D12 on the GPU, at each tile's tolerance" {
    if (!Headless.differentialRun()) return error.SkipZigTest;
    var vk: Headless = undefined;
    try vk.init(.{ .backend = .vulkan, .software = false, .optional_features = &acid.optional_features });
    defer vk.deinit();
    var dx: Headless = undefined;
    try dx.init(.{ .backend = .d3d12, .software = false, .optional_features = &acid.optional_features });
    defer dx.deinit();
    var via_vk: [acid.max_image_bytes]u8 = undefined;
    var via_dx: [acid.max_image_bytes]u8 = undefined;
    var failures: usize = 0;
    for (&acid.scenes) |*scene| {
        try native.readScene(&vk, scene, &via_vk);
        try native.readScene(&dx, scene, &via_dx);
        for (0..scene.tiles.len) |i| {
            var line: [256]u8 = undefined;
            const rep = acid.reportTile(&line, scene, i, &via_dx, &via_vk);
            if (!rep.ok) std.debug.print("{s}: D3D12 against Vulkan on {s}\n", .{ rep.text, dx.info.name() });
            failures += @intFromBool(!rep.ok);
        }
    }
    try std.testing.expectEqual(@as(usize, 0), vk.error_count + dx.error_count);
    try std.testing.expectEqual(@as(usize, 0), failures);
}

test "acid: the native scene draws the same pixels with its features and without, on one device" {
    var h: Headless = undefined;
    try h.init(.{ .optional_features = &acid.optional_features });
    defer h.deinit();
    for (acid.optional_features) |f| if (!h.has(f)) return error.SkipZigTest;
    const scene = &acid.scenes[acid.scenes.len - 1];
    try std.testing.expectEqualStrings("native", scene.name);
    var with: [acid.max_image_bytes]u8 = undefined;
    var without: [acid.max_image_bytes]u8 = undefined;
    try native.readSceneWith(&h, scene, &with, true);
    try native.readSceneWith(&h, scene, &without, false);
    for (scene.tiles, 0..) |tile, i| {
        const r = acid.compareTile(with[0..scene.byteSize()], without[0..scene.byteSize()], i, .{});
        errdefer std.debug.print("acid native/{s}: the feature's path differs from the fallback\n", .{tile.name});
        try std.testing.expect(r.within(.{}));
    }
    try std.testing.expectEqual(@as(usize, 0), h.error_count);
}
