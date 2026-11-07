//! No-crash test for the front end's phases so far: a seeded mutation loop (byte flips, deletions, splices) over WGSL
//! samples, asserting lexing, template discovery, parsing, rendering, name resolution, typing and diagnostic rendering return
//! and keep their invariants (a mutant that parses renders to text that parses to the same tree, and resolves).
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
    "struct S { a: f32, b: vec2<i32>, c: array<u32, 3> } const K = 3u; const V = vec3(1, 2.5, 3) * 2; var<private> g: S = S(1, vec2(1, 2), array(1u, 2u, 3u)); fn f(p: mat3x3f, i: u32) -> f32 { var v = vec4f(V, 1); v.xy = vec2f(v.zw); let m = p * v.xyz + vec3f(g.a); return m[i % 3u] + f32(g.c[K - 1u]) + v.w; }\n",
    "const A = 1 << 62; const B = 9223372036854775807 + 1; const C: i32 = -2147483648; const D: u32 = 4294967295; const E = 1e308 * 10; const F = 1.0f / 0.0f; const G = (-2147483647i - 1i) / -1i; const H = 5 / 0; const I = 0xffffffffu << 1u; const J = array<f32, 2 + 1>(1, 2, 3)[1]; const L = vec3u(1, 2, 3) >> vec3u(1);\n",
    "fn f(a: ptr<function, i32>) { var x = 1; let p = &x; let q = *p + 1; var arr: array<vec2f, 2>; let r = &arr[1]; let s = (*r).y; let t = arr[x].x + arr[1][0]; var m = mat2x3f(); let u = m[1][2]; let w = !(x < 3) && (u > 1.0 || t <= 2); let z = -(x ^ 3) | ~x & x; }\n",
    "@group(0) @binding(0) var t: texture_2d<f32>; @group(0) @binding(1) var s: sampler; @group(0) @binding(2) var w: texture_storage_2d<rgba8unorm, write>; @group(0) @binding(3) var<storage> h: array<u32>; fn f(p: vec2f, i: vec2i) { let a = textureSample(t, s, p, vec2(1, -1)) + textureSampleLevel(t, s, p, 0.0) + vec4f(textureLoad(t, i, 0)); textureStore(w, i, a); let d = textureDimensions(t, 1) + textureDimensions(w); let n = arrayLength(&h); max(1, 2); let z = textureStore(w, i, a); }\n",
    "const A = clamp(1, 0, 5) + max(vec2(1, 2), vec2(2, 1)).y; const B = sqrt(16.0) + pow(2.0, 3.0) + exp(1.0) + length(vec3(1.0, 2.0, 2.0)) + dot(vec2(1.0), vec2(2.0)); const C = cross(vec3(1.0, 0.0, 0.0), vec3(0.0, 1.0, 0.0)) + normalize(vec3(0.0, 3.0, 0.0)); const D = select(1, 2, true) + abs(-3) + sqrt(-1.0) + log(0.0) + mix(1.0, 2.0, 0.5) + smoothstep(1.0, 1.0, 0.5) + reflect(vec2(1.0), vec2(0.0, 1.0)).x; var<private> g: array<f32, max(2, 3) + u32(sqrt(4.0))>;\n",
    "fn f(x: f32, v: vec3f, c: bool) -> f32 { let a = mix(v, v, x) + mix(v, v, v) + smoothstep(v, v, v) + reflect(v, v) + step(v, v) + fract(v) + round(v) + inverseSqrt(v) + cosh(v) + atan2(v, v); let b = select(a, a, c) + select(a, a, vec3<bool>(c)); const k = fwidth(x) + fwidth(v).x + dot(v, v) + length(x); return x + b.x + k; }\n",
    "struct S { a: f32, b: vec2i } fn g(p: S, k: u32) -> S { var q = p; q.a += 1; q.b.x++; q.b = vec2i(1, 2); return q; } fn h() { } fn f(x: f32) -> f32 { var s: S; s = g(s, 1); let t = g(s, 2u).a; h(); h(g(s, 1)); let u = h(); s.a = x; (s.a) *= 2; for (var i = 0; i < 3; i++) { if (i == 1) { continue; } else if (x > 1.0) { break; } } return t + s.a; }\n",
    "fn f(a: i32) -> i32 { let l = 1; l = 2; l++; a--; const c = 3; c += 1; var v = vec3f(); v.xy = vec2f(); v.x /= 0; (*&v).x = 1.0; if (a) { return 1u; } for (;;) { return; } }\n",
    "@group(0) @binding(0) var t: texture_2d<f32>; @group(0) @binding(1) var s: sampler; @group(0) @binding(2) var<storage> r: array<u32>; struct S { n: u32, b: array<u32> } @group(0) @binding(3) var<storage, read_write> q: S; fn lib() -> vec4f { discard; return textureSample(t, s, vec2f()) + fwidth(vec4f()); } fn use(p: S, a: array<u32>) -> S { let x = r; let y = q; var z: S; var w = r; return p; } @vertex fn vs() -> @builtin(position) vec4f { return lib(); } @compute @workgroup_size(1) fn cs() { vs(); lib(); } @fragment fn fs() { lib(); }\n",
    "fn f() { var a: array<(f32), 2>; var<private> b: i32; var<function> c: vec3<(f32)>; var d; var e: texture_2d<f32>; while (true) { } loop { } switch 1 { default { } } _ = 1; return; break; continue; }\n",
    "struct V { @builtin(position) @invariant p: vec4f, @location(0) @interpolate(flat) i: u32, @location(1) @interpolate(linear, centroid) c: vec2f } struct U { a: vec3f, @align(16) b: array<vec4f, 2>, @size(32) c: f32 } @group(0) @binding(0) var<uniform> u: U; @group(0) @binding(1) var<storage, read_write> s: array<vec4f>; var<workgroup> w: array<f32, 8>; fn h() -> f32 { return w[0] + s[0].x + u.a.x; } @vertex fn vs(@builtin(vertex_index) i: u32, @location(0) p: vec2f) -> V { return V(); } @fragment fn fs(v: V, @builtin(front_facing) f: bool) -> @location(0) vec4f { return v.p; } @compute @workgroup_size(8, 4u, 1) fn cs(@builtin(global_invocation_id) id: vec3u) { s[id.x] = vec4f(h()); }\n",
    "@group(0) @binding(0) var t: texture_2d<f32>; @group(0) @binding(1) var s: sampler; var<private> pv: f32; fn g(v: f32) -> f32 { if (v > 0.0) { return pv; } return fwidth(v); } fn h(a: f32, b: f32) -> vec4f { var x = a; let p = &x; *p = g(b); var arr = array<f32, 4>(); arr[i32(x)] += 1.0; for (var i = 0; i < 4; i++) { if (x > f32(i)) { continue; } if (arr[i] > 2.0 && g(x) > 1.0) { break; } x += arr[0]; } return textureSample(t, s, vec2f(x)); } @fragment fn fs(@location(0) a: f32, @builtin(position) p: vec4f) -> @location(0) vec4f { if (a > 0.0) { discard; } let c = h(p.x, 1.0); if (c.x > a || p.y > 1.0) { return h(a, a); } for (var i = 0; i < 3; i++) { return h(1.0, 2.0); } return c; }\n",
    "@group(0) @binding(0) var<uniform> a: array<f32, 4>; struct S { x: f32, @align(4) @size(2) y: f32, @align(3) z: f32 } @group(1) @group(2) @binding(0.5) var<storage, write> b: S; var<private, read> c: texture_2d<f32>; @compute @workgroup_size(0, 65536u, 1i) fn cs(@location(0) @builtin(position, greater) p: f32) -> @builtin(sample_mask) i32 {} @vertex @fragment fn vs(s: S) -> @location(0) mat2x2f {} @id(0) @must_use fn g(@interpolate(flat) x: bool) -> @invariant f32 { return 1; }\n",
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
