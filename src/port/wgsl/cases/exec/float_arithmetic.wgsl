// expect: accept
// run add_f(1.5, 2.25) = 3.75
// run sub_f(1.0, 3.5) = -2.5
// run mul_f(-2.5, 4.0) = -10.0
// run div_f(1.0, 4.0) = 0.25
// run div_f(-9.0, 3.0) = -3.0
// run rem_f(7.5, 2.0) = 1.5
// run rem_f(-7.5, 2.0) = -1.5
// run rem_f(7.5, -2.0) = 1.5
// run vadd((1.0, 2.0, 3.0, 4.0), (0.5, 0.5, 0.5, 0.5)) = (1.5, 2.5, 3.5, 4.5)
// run vsub((1.0, 2.0, 3.0), (3.0, 2.0, 1.0)) = (-2.0, 0.0, 2.0)
// run vmul((1.0, -2.0), (3.0, 3.0)) = (3.0, -6.0)
// run vdiv((1.0, 3.0), (2.0, 4.0)) = (0.5, 0.75)
// run vrem((5.5, -5.5, 1.0), (2.0, 2.0, 3.0)) = (1.5, -1.5, 1.0)
fn add_f(a: f32, b: f32) -> f32 { return a + b; }
fn sub_f(a: f32, b: f32) -> f32 { return a - b; }
fn mul_f(a: f32, b: f32) -> f32 { return a * b; }
fn div_f(a: f32, b: f32) -> f32 { return a / b; }
fn rem_f(a: f32, b: f32) -> f32 { return a % b; }
fn vadd(a: vec4f, b: vec4f) -> vec4f { return a + b; }
fn vsub(a: vec3f, b: vec3f) -> vec3f { return a - b; }
fn vmul(a: vec2f, b: vec2f) -> vec2f { return a * b; }
fn vdiv(a: vec2f, b: vec2f) -> vec2f { return a / b; }
fn vrem(a: vec3f, b: vec3f) -> vec3f { return a % b; }
