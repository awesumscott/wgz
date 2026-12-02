//! The golden disassemblies (`golden.zig`): the synthetic lowering and execution cases, wgz's shader set, its wasm-only shaders and the samples must emit SPIR-V that disassembles to
//! exactly the checked-in text. A normal test run never writes a golden; `zig build spirv-golden` rewrites them.
const std = @import("std");
const cases = @import("wgsl_cases");
const texts = @import("wgz_shader_texts");
const wgsl = @import("../wgsl.zig");
const golden = @import("golden.zig");

const update_hint = "run `zig build spirv-golden` to rewrite the goldens, review the diff, and commit it";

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

test "wgz's shader set emits SPIR-V that disassembles to its golden" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var named: [texts.all.len]wgsl.golden.Named = undefined;
    for (texts.all, &named) |t, *n| n.* = .{ .name = t.name, .text = t.text };
    try expectSame("shaders", @embedFile("golden/shaders.spvasm"), try golden.dumpNamed(arena.allocator(), &named));
}

test "the wasm-only shaders emit SPIR-V that disassembles to their golden" {
    comptime std.debug.assert(wgsl.golden.sources.len == 2);
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    // The demo's shader is outside this package's path: the build copies it into the cases as the corpus.
    const demo = for (cases.corpus) |c| {
        if (std.mem.eql(u8, c.name, "demo.wgsl")) break c.text;
    } else return error.TestUnexpectedResult;
    const sources = [_][]const u8{ @embedFile("../../../wasm_check.zig"), demo };
    const goldens = [_][]const u8{ @embedFile("golden/wasm_check.spvasm"), @embedFile("golden/demo.spvasm") };
    for (wgsl.golden.sources, sources, goldens) |s, text, expected| {
        const shaders = try wgsl.golden.shadersOf(arena.allocator(), s.kind, text);
        try std.testing.expect(shaders.len > 0);
        try expectSame(s.name, expected, try golden.dumpAll(arena.allocator(), shaders));
    }
}

test "the samples emit SPIR-V that disassembles to their golden" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    try expectSame("samples", @embedFile("golden/samples.spvasm"), try golden.dumpSamples(arena.allocator()));
}

test "the synthetic lowering and execution cases emit SPIR-V that disassembles to their golden" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var n: usize = 0;
    @setEvalBranchQuota(200_000);
    inline for (cases.all) |c| {
        if (comptime std.mem.eql(u8, c.phase, "lower") or std.mem.eql(u8, c.phase, "exec")) {
            n += 1;
            var out: std.Io.Writer.Allocating = .init(arena.allocator());
            try golden.dump(arena.allocator(), &out.writer, c.name, c.text);
            try expectSame(c.name, @embedFile("golden/" ++ c.phase ++ "_" ++ c.name ++ ".spvasm"), out.written());
        }
    }
    try std.testing.expect(n > 0);
}
