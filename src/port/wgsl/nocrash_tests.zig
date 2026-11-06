//! No-crash test for the front end's phases so far: a seeded mutation loop (byte flips, deletions, splices) over WGSL
//! samples, asserting lexing, template discovery, parsing, rendering, name resolution and diagnostic rendering return and
//! keep their invariants (a mutant that parses renders to text that parses to the same tree, and resolves).
//! `std.testing.fuzz` is not used: a plain seeded loop runs identically in `zig build test` and under coverage.
const std = @import("std");
const harness = @import("harness_tests.zig");

const samples = [_][]const u8{
    "struct S { a: vec3f, @location(0) b: array<vec2f, 3>, }\n",
    "@group(0) @binding(1) var<storage, read_write> g: array<vec4<f32>>;\n",
    "fn f(x: f32) -> f32 { let y = x < 1.5e3 || x > 0x1p-2 ; return select(1.0, 2.0f, x >= 0.); }\n",
    "/* nested /* comment */ still */ const A: u32 = 0xFFu; // tail\n",
    "a<b>(c) x << 2u >>= 1; v[i] += 1i; if (a<b && c>d) { discard; }\r\nlet \u{e9}\u{20ac}\u{1f600} = 1;\u{2028}\u{85}\n",
    "texture_storage_2d<r32float, write> t; 1.e 0x 01 1e+ __x target #",
    "enable f16; diagnostic(off, a.b); @group(0) @binding(0) var<uniform> u: S; @compute @workgroup_size(8, 1) fn main(@builtin(global_invocation_id) id: vec3u) {}\n",
    "fn f(a: f32) -> f32 { var i = 0u; for (var j = 0; j < 3; j++) { i += 1u; } loop { if (a > 1.0) { break; } continuing { i++; break if i > 4u; } } switch i { case 1, 2: { return -a; } default { discard; } } while true { _ = a; } return (a + 1.0) * a[i].x; }\n",
    "struct S { a: array<S, 2> } const k = k2; const k2 = k; fn f(p: S) { let max = p; let p = max; var<private> v: ptr<function, f32>; f(g(p)); } fn g(x: S) -> S { { let x = x; } for (var i = 0; i < 2; i++) { var i = 1u; } return x; }\n",
    "@group(0) @binding(0) var<storage, read_write> a: array<vec4f>; @group(0) @binding(1) var t: texture_storage_2d<r32float, write>; fn f() { let r = read; var s: texture_2d<f32>; let q = sinh(read_write(a)); loop { let z = 1; continuing { z = x; } } }\n",
    "const A = 1 << 2 | 3; alias V = array<vec2<f32>, 4>; override o: f32; const_assert A > 0; struct S { @align(16) a: f32, b: ptr<function, u32>, } ;;\n",
};

test "mutated samples never crash the lexer or template discovery" {
    var prng: std.Random.DefaultPrng = .init(0x57475A);
    const rand = prng.random();
    var buf: [1024]u8 = undefined;
    for (samples) |s| {
        var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
        defer arena.deinit();
        try harness.exercise(arena.allocator(), s);
    }
    for (0..4000) |_| {
        var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
        defer arena.deinit();
        const base = samples[rand.uintLessThan(usize, samples.len)];
        @memcpy(buf[0..base.len], base);
        const len = harness.mutate(rand, &buf, base.len, &samples);
        try harness.exercise(arena.allocator(), buf[0..len]);
    }
}
