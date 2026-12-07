//! Tests of the uniformity analysis (`uniformity.zig`) that look at the whole note chain of an error: the cases in
//! `cases/uniformity/` only compare the first line, position and verdict, against Tint. The chains below are Tint's, measured.
const std = @import("std");
const check = @import("check.zig");
const diag = @import("diag.zig");
const parser = @import("parser.zig");
const resolve = @import("resolve.zig");
const source = @import("source.zig");
const uniformity = @import("uniformity.zig");

const Allocator = std.mem.Allocator;

const Position = struct { line: u32, col: u32, message: []const u8 };

/// Analyses `text`, which must pass every phase before uniformity, and returns the diagnostic if any.
fn analyzeText(arena: Allocator, text: []const u8) !?diag.Diagnostic {
    const parsed = try parser.parse(arena, text);
    try std.testing.expect(parsed.diagnostic == null);
    const lits = try check.scanLiterals(arena, parsed.ast);
    const res = try resolve.resolve(arena, parsed.ast);
    try std.testing.expect(res.diagnostic == null);
    const checked = try check.check(arena, parsed.ast, res, lits);
    try std.testing.expect(checked.diagnostic == null);
    return uniformity.analyze(arena, parsed.ast, res, &checked);
}

const prelude =
    \\@group(0) @binding(0) var t: texture_2d<f32>;
    \\@group(0) @binding(1) var s: sampler;
    \\@group(1) @binding(0) var<storage, read_write> rw: array<f32>;
    \\@group(1) @binding(1) var<storage, read> ro: array<f32>;
    \\var<private> pv: f32;
    \\
;
const first_line = 6;

/// Checks that `body` (after the prelude, so its first line is `first_line`) is rejected with `message` at `at` and the notes `notes`.
fn expectChain(body: []const u8, message: []const u8, at: [2]u32, notes: []const Position) !void {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const text = try std.mem.concat(arena.allocator(), u8, &.{ prelude, body });
    const d = (try analyzeText(arena.allocator(), text)) orelse return error.TestUnexpectedResult;
    const lc = source.lineCol(text, d.span.start);
    try std.testing.expectEqualStrings(message, d.message);
    try std.testing.expectEqual(at, [2]u32{ lc.line, lc.col });
    try std.testing.expectEqual(notes.len, d.notes.len);
    for (notes, d.notes) |want, got| {
        const nlc = source.lineCol(text, got.span.start);
        try std.testing.expectEqual(want.line, nlc.line);
        try std.testing.expectEqual(want.col, nlc.col);
        try std.testing.expectEqualStrings(want.message, got.message);
    }
}

const sample_message = "'textureSample' must only be called from uniform control flow";
const control = "control flow depends on possibly non-uniform value";

test "a built-in input is the source, and the if that depends on it is the control flow" {
    try expectChain(
        \\@fragment fn fs(@builtin(position) p: vec4f) -> @location(0) vec4f {
        \\  let x = p.x * 2.0;
        \\  if (x > 1.0) { return textureSample(t, s, p.xy); }
        \\  return vec4f(0);
        \\}
    , sample_message, .{ first_line + 2, 25 }, &.{
        .{ .line = first_line + 2, .col = 3, .message = control },
        .{ .line = first_line + 1, .col = 11, .message = "builtin 'p' of 'fs' may be non-uniform" },
    });
}

test "inputs, struct parameters, private variables and storage buffers name themselves" {
    try expectChain(
        \\@fragment fn fs(@location(0) a: f32) -> @location(0) vec4f {
        \\  if (a > 1.0) { return textureSample(t, s, vec2f(a)); }
        \\  return vec4f(0);
        \\}
    , sample_message, .{ first_line + 1, 25 }, &.{
        .{ .line = first_line + 1, .col = 3, .message = control },
        .{ .line = first_line + 1, .col = 7, .message = "user-defined input 'a' of 'fs' may be non-uniform" },
    });
    try expectChain(
        \\struct In { @builtin(position) pos: vec4f }
        \\@fragment fn fs(i: In) -> @location(0) vec4f {
        \\  if (i.pos.x > 1.0) { return textureSample(t, s, vec2f(1)); }
        \\  return vec4f(0);
        \\}
    , sample_message, .{ first_line + 2, 31 }, &.{
        .{ .line = first_line + 2, .col = 3, .message = control },
        .{ .line = first_line + 2, .col = 7, .message = "parameter 'i' of 'fs' may be non-uniform" },
    });
    try expectChain(
        \\@fragment fn fs() -> @location(0) vec4f {
        \\  if (pv > 1.0) { return textureSample(t, s, vec2f(1)); }
        \\  return vec4f(0);
        \\}
    , sample_message, .{ first_line + 1, 26 }, &.{
        .{ .line = first_line + 1, .col = 3, .message = control },
        .{ .line = first_line + 1, .col = 7, .message = "reading from module-scope private variable 'pv' may result in a non-uniform value" },
    });
    try expectChain(
        \\@fragment fn fs() -> @location(0) vec4f {
        \\  let p = &pv;
        \\  if (*p > 1.0) { return textureSample(t, s, vec2f(1)); }
        \\  return vec4f(0);
        \\}
    , sample_message, .{ first_line + 2, 26 }, &.{
        .{ .line = first_line + 2, .col = 3, .message = control },
        .{ .line = first_line + 2, .col = 8, .message = "reading from 'p' may result in a non-uniform value" },
    });
    try expectChain(
        \\@fragment fn fs() -> @location(0) vec4f {
        \\  if (rw[0] > 1.0) { return textureSample(t, s, vec2f(1)); }
        \\  return vec4f(0);
        \\}
    , sample_message, .{ first_line + 1, 29 }, &.{
        .{ .line = first_line + 1, .col = 3, .message = control },
        .{ .line = first_line + 1, .col = 7, .message = "reading from read_write storage buffer 'rw' may result in a non-uniform value" },
    });
}

test "results of calls name the call" {
    try expectChain(
        \\fn g() -> f32 { return pv; }
        \\@fragment fn fs() -> @location(0) vec4f {
        \\  if (g() > 0.0) { return textureSample(t, s, vec2f(1)); }
        \\  return vec4f(0);
        \\}
    , sample_message, .{ first_line + 2, 27 }, &.{
        .{ .line = first_line + 2, .col = 3, .message = control },
        .{ .line = first_line + 2, .col = 7, .message = "return value of 'g' may be non-uniform" },
    });
    try expectChain(
        \\@fragment fn fs(@builtin(position) p: vec4f) -> @location(0) vec4f {
        \\  let w = fwidth(p.x);
        \\  if (w > 0.0) { return textureSample(t, s, vec2f(1)); }
        \\  return vec4f(0);
        \\}
    , sample_message, .{ first_line + 2, 25 }, &.{
        .{ .line = first_line + 2, .col = 3, .message = control },
        .{ .line = first_line + 1, .col = 11, .message = "return value of 'fwidth' may be non-uniform" },
    });
    try expectChain(
        \\fn id(v: f32) -> f32 { return v; }
        \\@fragment fn fs(@location(0) a: f32) -> @location(0) vec4f {
        \\  if (id(a) > 0.0) { return textureSample(t, s, vec2f(1)); }
        \\  return vec4f(0);
        \\}
    , sample_message, .{ first_line + 2, 29 }, &.{
        .{ .line = first_line + 2, .col = 3, .message = control },
        .{ .line = first_line + 2, .col = 10, .message = "user-defined input 'a' of 'fs' may be non-uniform" },
    });
}

test "a requirement in a callee is reported there, with the call that leads to it" {
    try expectChain(
        \\fn g() -> vec4f { return textureSample(t, s, vec2f(1)); }
        \\@fragment fn fs(@location(0) a: f32) -> @location(0) vec4f {
        \\  if (a > 1.0) { return g(); }
        \\  return vec4f(0);
        \\}
    , sample_message, .{ first_line, 26 }, &.{
        .{ .line = first_line + 2, .col = 25, .message = "called by 'g' from 'fs'" },
        .{ .line = first_line + 2, .col = 3, .message = control },
        .{ .line = first_line + 2, .col = 7, .message = "user-defined input 'a' of 'fs' may be non-uniform" },
    });
    try expectChain(
        \\fn g() -> vec4f { return textureSample(t, s, vec2f(1)); }
        \\fn h() -> vec4f { return g(); }
        \\@fragment fn fs(@location(0) a: f32) -> @location(0) vec4f {
        \\  if (a > 1.0) { return h(); }
        \\  return vec4f(0);
        \\}
    , sample_message, .{ first_line, 26 }, &.{
        .{ .line = first_line + 3, .col = 25, .message = "called indirectly by 'h' from 'fs'" },
        .{ .line = first_line + 3, .col = 3, .message = control },
        .{ .line = first_line + 3, .col = 7, .message = "user-defined input 'a' of 'fs' may be non-uniform" },
    });
}

test "a requirement on a parameter is explained in the callee and then at the call" {
    try expectChain(
        \\fn g(v: f32) -> vec4f {
        \\  if (v > 0.0) { return textureSample(t, s, vec2f(1)); }
        \\  return vec4f(0);
        \\}
        \\@fragment fn fs(@location(0) a: f32) -> @location(0) vec4f {
        \\  return g(a);
        \\}
    , sample_message, .{ first_line + 1, 25 }, &.{
        .{ .line = first_line + 1, .col = 3, .message = control },
        .{ .line = first_line, .col = 6, .message = "parameter 'v' of 'g' may be non-uniform" },
        .{ .line = first_line + 5, .col = 12, .message = "possibly non-uniform value passed here" },
        .{ .line = first_line + 5, .col = 12, .message = "user-defined input 'a' of 'fs' may be non-uniform" },
    });
    try expectChain(
        \\fn g(v: f32) -> vec4f {
        \\  if (v > 0.0) { return textureSample(t, s, vec2f(1)); }
        \\  return vec4f(0);
        \\}
        \\fn h(w: f32) -> vec4f { return g(w); }
        \\@fragment fn fs(@location(0) a: f32) -> @location(0) vec4f {
        \\  return h(a);
        \\}
    , sample_message, .{ first_line + 1, 25 }, &.{
        .{ .line = first_line + 1, .col = 3, .message = control },
        .{ .line = first_line, .col = 6, .message = "parameter 'v' of 'g' may be non-uniform" },
        .{ .line = first_line + 4, .col = 34, .message = "possibly non-uniform value passed here" },
        .{ .line = first_line + 4, .col = 34, .message = "parameter 'w' of 'h' may be non-uniform" },
        .{ .line = first_line + 6, .col = 12, .message = "possibly non-uniform value passed here" },
        .{ .line = first_line + 6, .col = 12, .message = "user-defined input 'a' of 'fs' may be non-uniform" },
    });
}

test "the control flow named is the one nearest the source, also through a variable and a short circuit" {
    try expectChain(
        \\@fragment fn fs(@location(0) a: f32) -> @location(0) vec4f {
        \\  var x = 0.0;
        \\  if (a > 0.0) { x = 1.0; }
        \\  if (x > 0.0) { return textureSample(t, s, vec2f(1)); }
        \\  return vec4f(0);
        \\}
    , sample_message, .{ first_line + 3, 25 }, &.{
        .{ .line = first_line + 2, .col = 3, .message = control },
        .{ .line = first_line + 2, .col = 7, .message = "user-defined input 'a' of 'fs' may be non-uniform" },
    });
    try expectChain(
        \\@fragment fn fs(@builtin(position) p: vec4f) -> @location(0) vec4f {
        \\  let b = p.x > 0.0 && fwidth(p.x) > 0.0;
        \\  return vec4f(0);
        \\}
    , "'fwidth' must only be called from uniform control flow", .{ first_line + 1, 24 }, &.{
        .{ .line = first_line + 1, .col = 11, .message = control },
        .{ .line = first_line + 1, .col = 11, .message = "builtin 'p' of 'fs' may be non-uniform" },
    });
}

test "of several faults the last one in the function is reported" {
    try expectChain(
        \\@fragment fn fs(@location(0) a: f32, @location(1) b: f32) -> @location(0) vec4f {
        \\  if (a > 0.0) { let x = textureSample(t, s, vec2f(1)); }
        \\  if (b > 0.0) { let y = textureSample(t, s, vec2f(1)); }
        \\  return vec4f(0);
        \\}
    , sample_message, .{ first_line + 2, 26 }, &.{
        .{ .line = first_line + 2, .col = 3, .message = control },
        .{ .line = first_line + 2, .col = 7, .message = "user-defined input 'b' of 'fs' may be non-uniform" },
    });
}

test "of several requirements of a callee the first names the call-site fault, the last the parameter fault" {
    try expectChain(
        \\fn g() {
        \\  let a = textureSample(t, s, vec2f(1));
        \\  let b = textureSample(t, s, vec2f(2));
        \\}
        \\@fragment fn fs(@location(0) a: f32) -> @location(0) vec4f {
        \\  if (a > 0.0) { g(); }
        \\  return vec4f(0);
        \\}
    , sample_message, .{ first_line + 1, 11 }, &.{
        .{ .line = first_line + 5, .col = 18, .message = "called by 'g' from 'fs'" },
        .{ .line = first_line + 5, .col = 3, .message = control },
        .{ .line = first_line + 5, .col = 7, .message = "user-defined input 'a' of 'fs' may be non-uniform" },
    });
    try expectChain(
        \\fn g(v: f32) {
        \\  if (v > 0.0) { let a = textureSample(t, s, vec2f(1)); }
        \\  if (v > 1.0) { let b = textureSample(t, s, vec2f(2)); }
        \\}
        \\@fragment fn fs(@location(0) a: f32) -> @location(0) vec4f {
        \\  g(a);
        \\  return vec4f(0);
        \\}
    , sample_message, .{ first_line + 2, 26 }, &.{
        .{ .line = first_line + 2, .col = 3, .message = control },
        .{ .line = first_line, .col = 6, .message = "parameter 'v' of 'g' may be non-uniform" },
        .{ .line = first_line + 5, .col = 5, .message = "possibly non-uniform value passed here" },
        .{ .line = first_line + 5, .col = 5, .message = "user-defined input 'a' of 'fs' may be non-uniform" },
    });
}

test "loops: the exit test, a break and a continue make the rest of the body non-uniform" {
    try expectChain(
        \\@fragment fn fs(@location(0) a: f32) -> @location(0) vec4f {
        \\  for (var i = 0; f32(i) < a; i++) {
        \\    let q = textureSample(t, s, vec2f(1));
        \\  }
        \\  return vec4f(0);
        \\}
    , sample_message, .{ first_line + 2, 13 }, &.{
        .{ .line = first_line + 1, .col = 3, .message = control },
        .{ .line = first_line + 1, .col = 28, .message = "user-defined input 'a' of 'fs' may be non-uniform" },
    });
    try expectChain(
        \\@fragment fn fs(@location(0) a: f32) -> @location(0) vec4f {
        \\  for (var i = 0; i < 4; i++) {
        \\    let q = textureSample(t, s, vec2f(1));
        \\    if (a > f32(i)) { break; }
        \\  }
        \\  return vec4f(0);
        \\}
    , sample_message, .{ first_line + 2, 13 }, &.{
        .{ .line = first_line + 3, .col = 5, .message = control },
        .{ .line = first_line + 3, .col = 9, .message = "user-defined input 'a' of 'fs' may be non-uniform" },
    });
    try expectChain(
        \\@fragment fn fs(@location(0) a: f32) -> @location(0) vec4f {
        \\  for (var i = 0; i < 4; i++) {
        \\    if (a > f32(i)) { continue; }
        \\    let q = textureSample(t, s, vec2f(1));
        \\  }
        \\  return vec4f(0);
        \\}
    , sample_message, .{ first_line + 3, 13 }, &.{
        .{ .line = first_line + 2, .col = 5, .message = control },
        .{ .line = first_line + 2, .col = 9, .message = "user-defined input 'a' of 'fs' may be non-uniform" },
    });
}

test "a value read in a later iteration comes from the end of the previous one" {
    try expectChain(
        \\@fragment fn fs(@location(0) a: f32) -> @location(0) vec4f {
        \\  var v = 1.0;
        \\  for (var i = 0; i < 4; i++) {
        \\    if (v > 0.0) { let y = textureSample(t, s, vec2f(1)); }
        \\    v = a;
        \\  }
        \\  return vec4f(0);
        \\}
    , sample_message, .{ first_line + 3, 28 }, &.{
        .{ .line = first_line + 3, .col = 5, .message = control },
        .{ .line = first_line + 4, .col = 9, .message = "user-defined input 'a' of 'fs' may be non-uniform" },
    });
}

test "uniform programs pass, and the analysis follows variables, pointers, loops and calls" {
    const cases = [_][]const u8{
        // The value of a variable after a uniform overwrite is uniform again.
        "@fragment fn fs(@location(0) a: f32) -> @location(0) vec4f { var x = a; x = 1.0; if (x > 0.0) { return textureSample(t, s, vec2f(1)); } return vec4f(0); }",
        // A pointer let is its initializer: the write through it is the write to x.
        "@fragment fn fs(@location(0) a: f32) -> @location(0) vec4f { var x = a; let p = &x; *p = 1.0; if (x > 0.0) { return textureSample(t, s, vec2f(1)); } return vec4f(0); }",
        // A loop whose non-uniform value never reaches control flow.
        "@fragment fn fs(@location(0) a: f32) -> @location(0) vec4f { var n = 0.0; for (var i = 0; i < 4; i++) { n += a; } return textureSample(t, s, vec2f(1)) * n; }",
        // `discard` has no effect on uniformity.
        "@fragment fn fs(@location(0) a: f32) -> @location(0) vec4f { if (a > 0.0) { discard; } return textureSample(t, s, vec2f(1)); }",
        // A function that is only given a uniform value.
        "fn g(v: f32) -> vec4f { if (v > 0.0) { return vec4f(1); } return textureSample(t, s, vec2f(1)); } @fragment fn fs() -> @location(0) vec4f { return g(1.0); }",
        // A loop that only breaks or returns runs once.
        "@fragment fn fs(@location(0) a: f32) -> @location(0) vec4f { for (var i = 0; i < 4; i++) { return textureSample(t, s, vec2f(1)); } return vec4f(a); }",
        "@fragment fn fs(@location(0) a: f32) -> @location(0) vec4f { for (;;) { break; } return textureSample(t, s, vec2f(1)); }",
        // A loop with a uniform exit test and a break that is uniform.
        "@fragment fn fs() -> @location(0) vec4f { for (var i = 0; i < 4; i++) { if (ro[0] > 1.0) { break; } } return textureSample(t, s, vec2f(1)); }",
        // Constants, unary operators, address-of, parentheses around views and indexing a value need no uniformity.
        "const K = 2.0; @fragment fn fs(@location(0) a: f32) -> @location(0) vec4f { var v = vec2f(a, 1.0); let p = &v; (*p).x = K; let q = (&v); let n = arrayLength(&rw); let m = -a; let b = !(a > 0.0); let e = array<f32, 3>(a, a, a)[i32(a)]; if (K > 1.0) { return textureSample(t, s, vec2f(1)) + vec4f(f32(n), m, e, f32(b)); } return vec4f(0); }",
        // A read-only storage buffer is the same for every invocation.
        "@fragment fn fs() -> @location(0) vec4f { if (ro[0] > 0.0) { return textureSample(t, s, vec2f(1)); } return vec4f(0); }",
    };
    for (cases) |body| {
        var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
        defer arena.deinit();
        const text = try std.mem.concat(arena.allocator(), u8, &.{ prelude, body });
        const d = try analyzeText(arena.allocator(), text);
        if (d) |bad| std.debug.print("unexpected: {s}\n{s}\n", .{ bad.message, body });
        try std.testing.expect(d == null);
    }
}

test "the synchronization built-ins need uniform control flow, and a workgroup variable's value may be non-uniform" {
    try expectChain(
        \\@compute @workgroup_size(64) fn main(@builtin(local_invocation_index) li: u32) {
        \\  if (li > 3u) {
        \\    workgroupBarrier();
        \\  }
        \\}
    , "'workgroupBarrier' must only be called from uniform control flow", .{ first_line + 2, 5 }, &.{
        .{ .line = first_line + 1, .col = 3, .message = control },
        .{ .line = first_line + 1, .col = 7, .message = "builtin 'li' of 'main' may be non-uniform" },
    });
    try expectChain(
        \\var<workgroup> x: u32;
        \\fn g(c: u32) { if (c > 0u) { storageBarrier(); } }
        \\@compute @workgroup_size(1) fn main() {
        \\  g(x);
        \\}
    , "'storageBarrier' must only be called from uniform control flow", .{ first_line + 1, 30 }, &.{
        .{ .line = first_line + 1, .col = 16, .message = control },
        .{ .line = first_line + 1, .col = 6, .message = "parameter 'c' of 'g' may be non-uniform" },
        .{ .line = first_line + 3, .col = 5, .message = "possibly non-uniform value passed here" },
        .{ .line = first_line + 3, .col = 5, .message = "reading from workgroup storage variable 'x' may result in a non-uniform value" },
    });
    try expectChain(
        \\fn g() { textureBarrier(); }
        \\fn h() { g(); }
        \\@compute @workgroup_size(64) fn main(@builtin(local_invocation_index) li: u32) {
        \\  if (li == 0u) { h(); }
        \\}
    , "'textureBarrier' must only be called from uniform control flow", .{ first_line, 10 }, &.{
        .{ .line = first_line + 3, .col = 19, .message = "called indirectly by 'h' from 'main'" },
        .{ .line = first_line + 3, .col = 3, .message = control },
        .{ .line = first_line + 3, .col = 7, .message = "builtin 'li' of 'main' may be non-uniform" },
    });
}

test "workgroupUniformLoad needs uniform control flow and a uniform pointer, explained up to the source of the index" {
    const wul = "'workgroupUniformLoad' requires argument 0 to be uniform";
    const builtin_li = "builtin 'li' of 'main' may be non-uniform";
    try expectChain(
        \\var<workgroup> wg: array<u32, 64>;
        \\@compute @workgroup_size(64) fn main(@builtin(local_invocation_index) li: u32) {
        \\  let x = workgroupUniformLoad(&wg[li]);
        \\}
    , wul, .{ first_line + 2, 32 }, &.{
        .{ .line = first_line + 2, .col = 36, .message = builtin_li },
    });
    try expectChain(
        \\var<workgroup> wg: array<u32, 4>;
        \\@compute @workgroup_size(4) fn main(@builtin(local_invocation_index) li: u32) {
        \\  let p = &wg[li];
        \\  let a = workgroupUniformLoad(p);
        \\}
    , wul, .{ first_line + 3, 32 }, &.{
        .{ .line = first_line + 2, .col = 15, .message = builtin_li },
    });
    try expectChain(
        \\var<workgroup> wg: array<u32, 64>;
        \\fn g(i: u32) -> u32 { return workgroupUniformLoad(&wg[i]); }
        \\fn h(j: u32) -> u32 { return g(j); }
        \\@compute @workgroup_size(64) fn main(@builtin(local_invocation_index) li: u32) {
        \\  let a = h(li);
        \\}
    , wul, .{ first_line + 1, 51 }, &.{
        .{ .line = first_line + 1, .col = 55, .message = "parameter 'i' of 'g' may be non-uniform" },
        .{ .line = first_line + 2, .col = 32, .message = "possibly non-uniform value passed here" },
        .{ .line = first_line + 2, .col = 32, .message = "parameter 'j' of 'h' may be non-uniform" },
        .{ .line = first_line + 4, .col = 13, .message = "possibly non-uniform value passed here" },
        .{ .line = first_line + 4, .col = 13, .message = builtin_li },
    });
    try expectChain(
        \\var<workgroup> wg: array<u32, 64>;
        \\var<workgroup> k: u32;
        \\@compute @workgroup_size(64) fn main() {
        \\  let a = workgroupUniformLoad(&wg[k]);
        \\}
    , wul, .{ first_line + 3, 32 }, &.{
        .{ .line = first_line + 3, .col = 36, .message = "reading from workgroup storage variable 'k' may result in a non-uniform value" },
    });
    // Both requirements fail: the control flow's is reported.
    try expectChain(
        \\var<workgroup> wg: array<u32, 64>;
        \\@compute @workgroup_size(64) fn main(@builtin(local_invocation_index) li: u32) {
        \\  if (li > 0u) {
        \\    let x = workgroupUniformLoad(&wg[li]);
        \\  }
        \\}
    , "'workgroupUniformLoad' must only be called from uniform control flow", .{ first_line + 3, 13 }, &.{
        .{ .line = first_line + 2, .col = 3, .message = control },
        .{ .line = first_line + 2, .col = 7, .message = builtin_li },
    });
}

test "a long chain of operators does not use stack" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var text: std.ArrayList(u8) = .empty;
    try text.appendSlice(arena.allocator(), "@fragment fn fs(@location(0) a: f32) -> @location(0) vec4f { let x = a");
    for (0..20000) |_| try text.appendSlice(arena.allocator(), " + a");
    try text.appendSlice(arena.allocator(), "; return vec4f(x); }");
    try std.testing.expect((try analyzeText(arena.allocator(), text.items)) == null);
}
