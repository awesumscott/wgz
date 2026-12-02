// expect: accept
// run cmp_i(-1, 0) = (true, true, false, false)
// run cmp_i(3, 3) = (false, true, false, true)
// run eq_i(3, 3) = (true, false)
// run eq_i(-3, 3) = (false, true)
// run cmp_u(4294967295u, 1u) = (false, false, true, true)
// run cmp_u(2u, 2u) = (false, true, false, true)
// run eq_u(2u, 3u) = (false, true)
// run cmp_f(-0.5, 0.5) = (true, true, false, false)
// run cmp_f(1.0, nan) = (false, false, false, false)
// run eq_f(nan, nan) = (false, true)
// run eq_f(1.5, 1.5) = (true, false)
// run eq_b(true, false) = (false, true)
// run eq_b(false, false) = (true, false)
// run vlt((1, 5, -3), (2, 5, -4)) = (true, false, false)
// run vge_u((1u, 5u), (2u, 5u)) = (false, true)
// run veq((1.0, 2.0), (1.0, 3.0)) = (true, false)
// run vne_b((true, false), (true, true)) = (false, true)
fn cmp_i(a: i32, b: i32) -> vec4<bool> { return vec4<bool>((a < b), (a <= b), (a > b), (a >= b)); }
fn eq_i(a: i32, b: i32) -> vec2<bool> { return vec2<bool>(a == b, a != b); }
fn cmp_u(a: u32, b: u32) -> vec4<bool> { return vec4<bool>((a < b), (a <= b), (a > b), (a >= b)); }
fn eq_u(a: u32, b: u32) -> vec2<bool> { return vec2<bool>(a == b, a != b); }
fn cmp_f(a: f32, b: f32) -> vec4<bool> { return vec4<bool>((a < b), (a <= b), (a > b), (a >= b)); }
fn eq_f(a: f32, b: f32) -> vec2<bool> { return vec2<bool>(a == b, a != b); }
fn eq_b(a: bool, b: bool) -> vec2<bool> { return vec2<bool>(a == b, a != b); }
fn vlt(a: vec3<i32>, b: vec3<i32>) -> vec3<bool> { return a < b; }
fn vge_u(a: vec2<u32>, b: vec2<u32>) -> vec2<bool> { return a >= b; }
fn veq(a: vec2f, b: vec2f) -> vec2<bool> { return a == b; }
fn vne_b(a: vec2<bool>, b: vec2<bool>) -> vec2<bool> { return a != b; }
