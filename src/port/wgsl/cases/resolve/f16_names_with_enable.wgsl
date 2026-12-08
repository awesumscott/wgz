// expect: accept
// tint: reject  the oracle device lacks shader-f16
enable f16;
var<private> a: f16;
var<private> b: vec2h;
var<private> c: vec3<f16>;
var<private> d: mat2x4h;
var<private> e: mat3x2<f16>;
var<private> g: array<vec4h, 2>;
