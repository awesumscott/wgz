// expect: accept
struct S { a: vec2f }
fn g(p: vec3<f32>, q: array<S, 2>, r: mat2x2f) -> S { return q[0]; }
