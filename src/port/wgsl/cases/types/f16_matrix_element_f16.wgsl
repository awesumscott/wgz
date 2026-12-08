// expect: accept
// tint: reject  the oracle device lacks shader-f16
enable f16;
var<private> a: mat2x2<f16>;
var<private> b: mat4x3h = mat4x3h();
var<private> c: mat2x2h = mat2x2(1h, 2h, 3h, 4h);
var<private> d = mat2x2(vec2h(1, 2), vec2(3, 4));
