// expect: accept
const n = 4;
var<private> a: array<f32, max(2, 3)>;
var<private> b: array<f32, select(2, 3, true)>;
var<private> c: array<f32, u32(sqrt(16.0))>;
var<private> d: array<f32, n + abs(-2)>;
fn f() { var l: array<vec2f, clamp(3, 1, 4)>; }
