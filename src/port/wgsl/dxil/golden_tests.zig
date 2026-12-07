//! The golden listings (`golden.zig`): the synthetic lowering and execution cases, wgz's shader set, its wasm-only shaders and the
//! SPIR-V samples must emit DXIL that lists as exactly the checked-in text. A normal test run never writes a golden;
//! `zig build dxil-golden` rewrites them.
const std = @import("std");
const cases = @import("wgsl_cases");
const texts = @import("wgz_shader_texts");
const wgsl = @import("../wgsl.zig");
const golden = @import("golden.zig");

const update_hint = "run `zig build dxil-golden` to rewrite the goldens, review the diff, and commit it";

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

test "a shader whose workgroup D3D12 refuses dumps as not emitted" {
    var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    try golden.dump(std.testing.allocator, &out.writer, "big", "@compute @workgroup_size(2048) fn main() {}");
    try std.testing.expectEqualStrings("; not emitted: its workgroup is larger than D3D12 allows\n", out.written());
}

test "wgz's shader set emits DXIL that lists as its golden" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var named: [texts.all.len]wgsl.golden.Named = undefined;
    for (texts.all, &named) |t, *n| n.* = .{ .name = t.name, .text = t.text };
    try expectSame("shaders", @embedFile("golden/shaders.ll"), try golden.dumpNamed(arena.allocator(), &named));
}

test "the wasm-only shaders emit DXIL that lists as their golden" {
    comptime std.debug.assert(wgsl.golden.sources.len == 2);
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    // The demo's shader is outside this package's path: the build copies it into the cases as the corpus.
    const demo = for (cases.corpus) |c| {
        if (std.mem.eql(u8, c.name, "demo.wgsl")) break c.text;
    } else return error.TestUnexpectedResult;
    const sources = [_][]const u8{ @embedFile("../../../wasm_check.zig"), demo };
    const goldens = [_][]const u8{ @embedFile("golden/wasm_check.ll"), @embedFile("golden/demo.ll") };
    for (wgsl.golden.sources, sources, goldens) |s, src, expected| {
        const shaders = try wgsl.golden.shadersOf(arena.allocator(), s.kind, src);
        try std.testing.expect(shaders.len > 0);
        try expectSame(s.name, expected, try golden.dumpAll(arena.allocator(), shaders));
    }
}

test "the samples emit DXIL that lists as their golden" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    try expectSame("samples", @embedFile("golden/samples.ll"), try golden.dumpSamples(arena.allocator()));
}

test "the synthetic lowering and execution cases emit DXIL that lists as their golden" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var n: usize = 0;
    @setEvalBranchQuota(200_000);
    inline for (cases.all) |c| {
        if (comptime std.mem.eql(u8, c.phase, "lower") or std.mem.eql(u8, c.phase, "exec")) {
            n += 1;
            var out: std.Io.Writer.Allocating = .init(arena.allocator());
            try golden.dump(arena.allocator(), &out.writer, c.name, c.text);
            try expectSame(c.name, @embedFile("golden/" ++ c.phase ++ "_" ++ c.name ++ ".ll"), out.written());
        }
    }
    try std.testing.expect(n > 0);
}
