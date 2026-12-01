//! The golden IR dumps (`golden.zig`): lowering wgz's own shaders and the synthetic lowering cases must dump to exactly the
//! checked-in text. A normal test run never writes a golden; `zig build wgsl-golden` rewrites them (review the diff, then commit).
const std = @import("std");
const cases = @import("wgsl_cases");
const golden = @import("golden.zig");

const update_hint = "run `zig build wgsl-golden` to rewrite the goldens, review the diff, and commit it";

/// Fails (printing the first differing line) unless `actual` equals `expected`.
fn expectSame(name: []const u8, expected: []const u8, actual: []const u8) !void {
    if (std.mem.eql(u8, expected, actual)) return;
    var want = std.mem.splitScalar(u8, expected, '\n');
    var got = std.mem.splitScalar(u8, actual, '\n');
    var line: usize = 1;
    while (true) : (line += 1) {
        const w = want.next();
        const g = got.next();
        if (w == null and g == null) break;
        if (w != null and g != null and std.mem.eql(u8, w.?, g.?)) continue;
        std.debug.print("{s}: line {d} differs\n  golden: {s}\n  actual: {s}\n{s}\n", .{ name, line, w orelse "(end)", g orelse "(end)", update_hint });
        break;
    }
    return error.TestUnexpectedResult;
}

const wgz_sources = [_][]const u8{
    @embedFile("../../acid.zig"),
    @embedFile("../../gpu_tests.zig"),
    @embedFile("../../fault_tests.zig"),
    @embedFile("../../wasm_check.zig"),
};

const wgz_goldens = [_][]const u8{
    @embedFile("golden/acid.ir"),
    @embedFile("golden/gpu_tests.ir"),
    @embedFile("golden/fault_tests.ir"),
    @embedFile("golden/wasm_check.ir"),
    @embedFile("golden/demo.ir"),
};

test "wgz's own shaders lower to their golden IR" {
    comptime std.debug.assert(wgz_sources.len + 1 == golden.sources.len and wgz_goldens.len == golden.sources.len);
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    // The demo's shader is outside this package's path: the build copies it into the cases as the corpus.
    const demo = for (cases.corpus) |c| {
        if (std.mem.eql(u8, c.name, "demo.wgsl")) break c.text;
    } else return error.TestUnexpectedResult;
    const texts = wgz_sources ++ [_][]const u8{demo};
    for (golden.sources, texts, wgz_goldens) |s, text, expected| {
        const shaders = try golden.shadersOf(arena.allocator(), s.kind, text);
        try std.testing.expect(shaders.len > 0);
        try expectSame(s.name, expected, try golden.dumpAll(arena.allocator(), shaders));
    }
}

test "the synthetic lowering cases lower to their golden IR" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var n: usize = 0;
    for (cases.all) |c| {
        if (!std.mem.eql(u8, c.phase, "lower")) continue;
        n += 1;
        const expected = c.ir orelse {
            std.debug.print("lower/{s}: no golden file; {s}\n", .{ c.name, update_hint });
            return error.TestUnexpectedResult;
        };
        var out: std.Io.Writer.Allocating = .init(arena.allocator());
        try golden.dump(arena.allocator(), &out.writer, c.name, c.text);
        try expectSame(c.name, expected, out.written());
    }
    try std.testing.expect(n > 0);
}
