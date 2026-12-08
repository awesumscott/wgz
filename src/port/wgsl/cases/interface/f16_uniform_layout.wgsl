// expect: accept
// tint: reject  the oracle device lacks shader-f16
enable f16;
struct U { a: f16, b: f16, c: vec2h, d: vec4h, e: vec3h, f: f16, @align(16) g: vec4h, m: mat2x2h }
@group(0) @binding(0) var<uniform> u: U;
@fragment fn fs() -> @location(0) vec4f { return vec4f(u.d + u.g + vec4h(u.e, u.a + u.b + u.f) + vec4h(u.c, u.m[1])); }
