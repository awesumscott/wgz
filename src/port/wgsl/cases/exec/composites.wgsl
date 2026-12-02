// expect: accept
// run swz((1.0, 2.0, 3.0, 4.0)) = (4.0, 4.0, 1.0)
// run swz2((1u, 2u)) = (2u, 1u, 2u, 1u)
// run splat_f(2.5) = (2.5, 2.5, 2.5)
// run splat_b(true) = (true, true)
// run comp((1.0, 2.0), 3.0) = (1.0, 2.0, 3.0, 3.0)
// run mk(3u, 1.5) = (3u, (1.5, 1.5), ((1.5, 0.0), (0.0, 3.0)))
// run member((3u, (1.5, 2.5), ((1.5, 0.0), (0.0, 3.0)))) = 5.5
// run arr3(1.0) = (1.0, 2.0, 3.0)
// run ends((5, 6, 7)) = 12
// run mat_cols((1.0, 2.0), (3.0, 4.0)) = ((1.0, 2.0), (3.0, 4.0))
struct S { n: u32, v: vec2f, m: mat2x2f }
fn swz(v: vec4f) -> vec3f { return v.wwx; }
fn swz2(v: vec2<u32>) -> vec4<u32> { return v.yxyx; }
fn splat_f(x: f32) -> vec3f { return vec3f(x); }
fn splat_b(x: bool) -> vec2<bool> { return vec2<bool>(x); }
fn comp(v: vec2f, s: f32) -> vec4f { return vec4f(v, s, s); }
fn mk(n: u32, x: f32) -> S { return S(n, vec2f(x), mat2x2f(x, 0.0, 0.0, f32(n))); }
fn member(s: S) -> f32 { return s.v.y + s.m[1].y; }
fn arr3(x: f32) -> array<f32, 3> { return array<f32, 3>(x, x + 1.0, x + 2.0); }
fn ends(a: array<i32, 3>) -> i32 { return a[0] + a[2]; }
fn mat_cols(a: vec2f, b: vec2f) -> mat2x2f { return mat2x2f(a, b); }
