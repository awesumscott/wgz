//! Round trips over wgz's own shaders. They are not copied: the WGSL is read out of the Zig sources that embed it
//! (`\\` multiline strings and the one-line string in `wasm_check.zig`), so a shader that changes there is tested as it
//! changes. The web demo's shader is `web/demo/demo.wgsl`, outside this module's package path; `case_tests.zig` reads it
//! through the build's `cases` module.
const std = @import("std");
const tests = @import("parser_tests.zig");
const golden = @import("golden.zig");

const blocks = golden.blocks;
const oneLineShaders = golden.oneLineShaders;

fn expectAllRoundTrip(shaders: []const []const u8, expected_count: usize) !void {
    try std.testing.expectEqual(expected_count, shaders.len);
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    for (shaders) |s| _ = try tests.expectRoundTrip(arena.allocator(), s);
}

test "acid.zig shaders round trip" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const found = try blocks(arena.allocator(), @embedFile("../../acid.zig"));
    // The 10 shaders of the inventory, plus the prelude block they share.
    try expectAllRoundTrip(found, found.len);
    try std.testing.expect(found.len >= 10);
}

test "gpu_tests.zig shaders round trip" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const found = try blocks(arena.allocator(), @embedFile("../../gpu_tests.zig"));
    try expectAllRoundTrip(found, found.len);
    try std.testing.expect(found.len >= 7);
}

test "fault_tests.zig shaders round trip" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const found = try blocks(arena.allocator(), @embedFile("../../fault_tests.zig"));
    try expectAllRoundTrip(found, 1);
}

test "wasm_check.zig shader round trips" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const found = try oneLineShaders(arena.allocator(), @embedFile("../../wasm_check.zig"));
    try expectAllRoundTrip(found, 1);
}
