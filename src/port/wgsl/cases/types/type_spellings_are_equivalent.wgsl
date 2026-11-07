// expect: accept
var<private> a: vec3<f32> = vec3f();
var<private> b: vec3f = vec3<f32>();
var<private> c: mat2x3f = mat2x3<f32>();
var<private> d: vec2<bool>;
var<private> e: array<vec2i, 3>;
var<private> ff: array<array<f32, 2>, 3>;
var<private> g: array<f32, 2u>;
var<private> h: vec4<u32> = vec4u(1, 2, 3, 4);
fn f(p: vec3<f32>) -> vec3f { return p + a + b; }
