// expect: accept
fn max(a: f32, b: f32) -> f32 { return a; }
struct vec3f { a: f32 }
const sin = 1.0;
fn f() -> f32 { var v: vec3f; return max(v.a, sin); }
