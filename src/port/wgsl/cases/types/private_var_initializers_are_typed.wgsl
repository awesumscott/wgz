// expect: accept
const k = 2;
var<private> a: array<f32, 3> = array<f32, 3>(1, 2, k);
var<private> b = vec2(1, 2) + k;
var<private> c: vec3<u32> = vec3<u32>(1, 2, 3) * 2;
