//! The `// run` and `// trap` lines of the lowering and execution cases, run through the IR interpreter (`ir_interp.zig`). It
//! pins what the verifier cannot: that lowering computes what WGSL says. Float results compare within the line's tolerance.
const std = @import("std");
const cases = @import("wgsl_cases");
const wgsl = @import("wgsl.zig");
const interp = wgsl.ir_interp;

/// Runs the `// global`, `// run` and `// trap` lines of `text`; returns how many runs were checked.
fn runCase(gpa: std.mem.Allocator, name: []const u8, text: []const u8) !usize {
    var result = try wgsl.compile(gpa, .{ .path = name, .text = text });
    defer result.deinit();
    const m = &result.module.?;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const header = try interp.parseHeader(arena.allocator(), m, text);
    for (header.runs) |run| {
        var mc: interp.Machine = try .init(arena.allocator(), m, header.globals);
        const got = mc.call(run.func, run.args);
        if (run.trap) {
            std.testing.expectError(error.Trap, got) catch |e| {
                std.debug.print("{s}: `{s}` should have trapped\n", .{ name, run.line });
                return e;
            };
            continue;
        }
        const ret = try got;
        if (run.result) |want| {
            if (!interp.approxEqual(want, ret.?, run.tolerance)) {
                std.debug.print("{s}: `{s}` returned {any}\n", .{ name, run.line, ret.? });
                return error.TestUnexpectedResult;
            }
        }
        for (run.globals) |g| {
            if (!interp.approxEqual(g.value, mc.globals[g.global], interp.run_tolerance)) {
                std.debug.print("{s}: `{s}`: global {s} is {any}\n", .{ name, run.line, m.globals[g.global].name, mc.globals[g.global] });
                return error.TestUnexpectedResult;
            }
        }
    }
    return header.runs.len;
}

test "the lowering and execution cases compute what their run lines say" {
    var total: usize = 0;
    for (cases.all) |c| {
        if (!std.mem.eql(u8, c.phase, "lower") and !std.mem.eql(u8, c.phase, "exec")) continue;
        total += runCase(std.testing.allocator, c.name, c.text) catch |e| {
            std.debug.print("{s}/{s}\n", .{ c.phase, c.name });
            return e;
        };
    }
    try std.testing.expect(total >= 40);
}

test "a header line that names nothing or is malformed is BadHeader" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const body = "var<private> g: u32;\nfn f(v: vec2f) -> f32 { return v.x; }\n";
    const result = try wgsl.compile(a, .{ .path = "h.wgsl", .text = body });
    const m = &result.module.?;
    for ([_][]const u8{
        "// run nope() = 1.0\n",
        "// run f((1.0, 2.0) = 1.0\n",
        "// run f((1.0 2.0)) = 1.0\n",
        "// run f(1.0) = 1.0\n",
        "// run f((1.0, 2.0)) 1.0\n",
        "// global h = 1u\n",
        "// global g 1u\n",
        "// run f((1.0, 2.0)) = 1.0 ; g 1u\n",
    }) |line| {
        try std.testing.expectError(error.BadHeader, interp.parseHeader(a, m, line));
    }
    const ok = try interp.parseHeader(a, m, "// global g = 3u\n// run f((1.0, 2.0)) = 1.0 ~ 0.5 ; g = 3u\n// trap f((nan, inf))\n// other\nfn x() {}\n// run ignored() = 0\n");
    try std.testing.expectEqual(@as(f32, 0.5), ok.runs[0].tolerance);
    try std.testing.expectEqual(interp.run_tolerance, ok.runs[1].tolerance);
    try std.testing.expectEqual(@as(usize, 1), ok.globals.len);
    try std.testing.expectEqual(@as(usize, 2), ok.runs.len);
    try std.testing.expect(ok.runs[1].trap and ok.runs[1].result == null);
    try std.testing.expect(std.math.isNan(ok.runs[1].args[0].agg[0].f));
}

test "the interpreter traps where SPIR-V is undefined, and on textures" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const result = try wgsl.compile(a, .{ .path = "t.wgsl", .text =
        \\@group(0) @binding(0) var t: texture_2d<f32>;
        \\fn fetch() -> vec4f { return textureLoad(t, vec2i(0, 0), 0); }
        \\fn div(x: i32, y: i32) -> i32 { return x / y; }
    });
    const m = &result.module.?;
    var mc: interp.Machine = try .init(a, m, &.{});
    try std.testing.expectError(error.Trap, mc.call(0, &.{}));
    // The division without lowering's guard: its divisor replaced by the raw parameter.
    const insts = @constCast(m.functions[1].insts);
    const y = for (insts, 0..) |in, k| {
        if (in.op == .param and in.op.param == 1) break k;
    } else unreachable;
    for (insts) |*in| {
        if (in.op == .binary and in.op.binary.op == .div) in.op.binary.rhs = @intCast(y);
    }
    try std.testing.expectError(error.Trap, mc.call(1, &.{ .{ .i = 1 }, .{ .i = 0 } }));
}

test "approxEqual compares within the tolerance and never matches a pointer" {
    const one: interp.V = .{ .f = 1.0 };
    try std.testing.expect(interp.approxEqual(one, .{ .f = 1.000001 }, 1e-5));
    try std.testing.expect(!interp.approxEqual(one, .{ .f = 1.001 }, 1e-5));
    try std.testing.expect(!interp.approxEqual(one, .{ .u = 1 }, 1e-5));
    const p: interp.V = .{ .ptr = .{ .root = .{ .local = 0 }, .path = &.{} } };
    try std.testing.expect(!interp.approxEqual(p, p, 1e-5));
}
