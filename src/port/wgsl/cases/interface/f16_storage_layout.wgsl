// expect: accept
// tint: reject  the oracle device lacks shader-f16
enable f16;
struct S { a: f16, b: vec3h, c: f32, d: array<vec3h, 2>, e: mat2x3h, g: vec2h, h: f16 }
@group(0) @binding(0) var<storage, read_write> s: S;
@group(0) @binding(1) var<storage> r: array<vec3h>;
@compute @workgroup_size(1) fn main() { s.a = s.h + r[0].x; s.d[1] = s.b; s.e[0] = r[arrayLength(&r) - 1]; }
