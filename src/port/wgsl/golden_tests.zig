//! The golden IR dumps (`golden.zig`): lowering wgz's own shaders and the synthetic lowering cases must dump to exactly the
//! checked-in text. A normal test run never writes a golden; `zig build wgsl-golden` rewrites them (review the diff, then commit).
const std = @import("std");
const cases = @import("wgsl_cases");
const texts = @import("wgz_shader_texts");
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

const wasm_check_source = @embedFile("../../wasm_check.zig");

const wasm_check_golden = @embedFile("golden/wasm_check.ir");
const demo_golden = @embedFile("golden/demo.ir");
const shaders_golden = @embedFile("golden/shaders.ir");

test "wgz's shader set lowers to its golden IR" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var named: [texts.all.len]golden.Named = undefined;
    for (texts.all, &named) |t, *n| n.* = .{ .name = t.name, .text = t.text };
    try expectSame("shaders", shaders_golden, try golden.dumpNamed(arena.allocator(), &named));
}

test "the wasm-only shaders lower to their golden IR" {
    comptime std.debug.assert(golden.sources.len == 2);
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    // The demo's shader is outside this package's path: the build copies it into the cases as the corpus.
    const demo = for (cases.corpus) |c| {
        if (std.mem.eql(u8, c.name, "demo.wgsl")) break c.text;
    } else return error.TestUnexpectedResult;
    for (golden.sources, [_][]const u8{ wasm_check_source, demo }, [_][]const u8{ wasm_check_golden, demo_golden }) |s, text, expected| {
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

test "a shader that does not compile dumps as its rendered diagnostic" {
    var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    try golden.dump(std.testing.allocator, &out.writer, "bad", "fn f() { let x = 1 +; }");
    try std.testing.expectEqualStrings("bad:1:21: error: unable to parse right side of + expression\nfn f() { let x = 1 +; }\n                    ^\n", out.written());
}
