// expect: accept
// run f_from_i(-16777216) = -16777216.0
// run f_from_u(4294967040u) = 4294967040.0
// run i_from_f(-2.5) = -2
// run i_from_f(2147483520.0) = 2147483520
// run i_from_f(10000000000.0) = 2147483647
// run i_from_f(-10000000000.0) = -2147483648
// run i_from_f(nan) = 0
// run i_from_f(inf) = 2147483647
// run i_from_f(-inf) = -2147483648
// run u_from_f(-1.5) = 0u
// run u_from_f(0.99) = 0u
// run u_from_f(4294967040.0) = 4294967040u
// run u_from_f(10000000000.0) = 4294967295u
// run u_from_f(nan) = 0u
// run u_from_f(inf) = 4294967295u
// run u_from_i(-1) = 4294967295u
// run i_from_u(2147483648u) = -2147483648
// run b_from_i(-3) = true
// run b_from_i(0) = false
// run b_from_u(0u) = false
// run b_from_f(0.0) = false
// run b_from_f(-0.0) = false
// run b_from_f(nan) = true
// run b_from_f(0.25) = true
// run f_from_b(true) = 1.0
// run i_from_b(false) = 0
// run u_from_b(true) = 1u
// run vf_from_i((1, -1)) = (1.0, -1.0)
// run vf_from_u((7u, 0u, 3u)) = (7.0, 0.0, 3.0)
// run vi_from_f((1.5, -1.5, 3000000000.0)) = (1, -1, 2147483647)
// run vu_from_f((1.5, -1.5, 5000000000.0, nan)) = (1u, 0u, 4294967295u, 0u)
// run vb_from_u((0u, 7u)) = (false, true)
// run vb_from_f((nan, 0.0)) = (true, false)
// run vf_from_b((true, false, true)) = (1.0, 0.0, 1.0)
// run vi_from_b((false, true)) = (0, 1)
fn f_from_i(a: i32) -> f32 { return f32(a); }
fn f_from_u(a: u32) -> f32 { return f32(a); }
fn i_from_f(a: f32) -> i32 { return i32(a); }
fn u_from_f(a: f32) -> u32 { return u32(a); }
fn u_from_i(a: i32) -> u32 { return u32(a); }
fn i_from_u(a: u32) -> i32 { return i32(a); }
fn b_from_i(a: i32) -> bool { return bool(a); }
fn b_from_u(a: u32) -> bool { return bool(a); }
fn b_from_f(a: f32) -> bool { return bool(a); }
fn f_from_b(a: bool) -> f32 { return f32(a); }
fn i_from_b(a: bool) -> i32 { return i32(a); }
fn u_from_b(a: bool) -> u32 { return u32(a); }
fn vf_from_i(a: vec2<i32>) -> vec2f { return vec2f(a); }
fn vf_from_u(a: vec3<u32>) -> vec3f { return vec3f(a); }
fn vi_from_f(a: vec3f) -> vec3<i32> { return vec3<i32>(a); }
fn vu_from_f(a: vec4f) -> vec4<u32> { return vec4<u32>(a); }
fn vb_from_u(a: vec2<u32>) -> vec2<bool> { return vec2<bool>(a); }
fn vb_from_f(a: vec2f) -> vec2<bool> { return vec2<bool>(a); }
fn vf_from_b(a: vec3<bool>) -> vec3f { return vec3f(a); }
fn vi_from_b(a: vec2<bool>) -> vec2<i32> { return vec2<i32>(a); }
