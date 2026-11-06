//! Round trips over wgz's own shaders. They are not copied: the WGSL is read out of the Zig sources that embed it
//! (`\\` multiline strings and the one-line string in `wasm_check.zig`), so a shader that changes there is tested as it
//! changes. The exception is `web/demo/main.zig`, which sits outside this module's package path: `corpus/web_demo.wgsl`
//! is a copy of its shader.
const std = @import("std");
const tests = @import("parser_tests.zig");

/// The WGSL blocks of a Zig source: each run of `\\` lines is one block. A block that follows a line ending in
/// `prelude ++` is also returned with the first block (the shared prelude) in front of it, as the code composes it.
/// Format arguments (`{s}`) become the name `x` and `{{`/`}}` their literal brace.
fn blocks(gpa: std.mem.Allocator, zig_source: []const u8) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    var cur: std.Io.Writer.Allocating = .init(gpa);
    var in_block = false;
    var after_prelude = false;
    var prelude: []const u8 = "";
    var lines = std.mem.splitScalar(u8, zig_source, '\n');
    while (true) {
        const line = lines.next();
        const trimmed = if (line) |l| std.mem.trimStart(u8, l, " \t") else "";
        if (line != null and std.mem.startsWith(u8, trimmed, "\\\\")) {
            if (in_block) try cur.writer.writeByte('\n');
            try cur.writer.writeAll(trimmed[2..]);
            in_block = true;
            continue;
        }
        if (in_block) {
            var text = cur.written();
            if (std.mem.indexOf(u8, text, "{s}") != null) {
                text = try std.mem.replaceOwned(u8, gpa, text, "{s}", "x");
                text = try std.mem.replaceOwned(u8, gpa, text, "{{", "{");
                text = try std.mem.replaceOwned(u8, gpa, text, "}}", "}");
            }
            text = try gpa.dupe(u8, text);
            if (after_prelude) {
                try out.append(gpa, try std.mem.concat(gpa, u8, &.{ prelude, "\n", text }));
            } else try out.append(gpa, text);
            if (out.items.len == 1 and std.mem.indexOf(u8, text, "@vertex fn vs(") != null) prelude = text;
            cur = .init(gpa);
            in_block = false;
        }
        if (line == null) break;
        after_prelude = std.mem.endsWith(u8, std.mem.trimEnd(u8, trimmed, " \t\r"), "prelude ++");
    }
    return out.items;
}

fn oneLineShaders(gpa: std.mem.Allocator, zig_source: []const u8) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    const key = ".wgsl = \"";
    var rest = zig_source;
    while (std.mem.indexOf(u8, rest, key)) |at| {
        rest = rest[at + key.len ..];
        const end = std.mem.indexOfScalar(u8, rest, '"').?;
        try out.append(gpa, rest[0..end]);
    }
    return out.items;
}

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

test "the web demo shader round trips" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const canonical = try tests.expectRoundTrip(arena.allocator(), @embedFile("corpus/web_demo.wgsl"));
    try std.testing.expect(std.mem.indexOf(u8, canonical, "fn vs(@builtin(vertex_index) i: u32) -> VOut {") != null);
}
