// expect: accept
// tint: reject  the oracle device lacks shader-f16
// run i_from_h(-2.5h) = -2
// run i_from_h(65504h) = 65504
// run i_from_h(inf) = 2147483647
// run i_from_h(-inf) = -2147483648
// run i_from_h(nan) = 0
// run u_from_h(-2.5h) = 0u
// run u_from_h(65504h) = 65504u
// run u_from_h(inf) = 4294967295u
// run h_from_f(0.1) = 0.0999755859375h
// run h_from_f(65519.0) = 65504h
// run f_from_h(0.1h) = 0.0999755859375
// run h_from_i(-3) = -3h
// run h_from_i(2049) = 2048h
// run h_from_u(4097u) = 4096h
// run h_from_b(true) = 1h
// run b_from_h(-0.0h) = false
// run b_from_h(0.5h) = true
// run vh_from_vu((1u, 3u)) = (1h, 3h)
// run vi_from_vh((1.5h, -1.5h, 65504h)) = (1, -1, 65504)
// run mh_from_mf(((1.0, 2.0), (3.0, 0.1))) = ((1h, 2h), (3h, 0.0999755859375h))
// run mf_from_mh(((1h, 2h, 3h), (4h, 5h, 6h))) = ((1.0, 2.0, 3.0), (4.0, 5.0, 6.0))
// run with_abstract(1.5h) = 3.5h
// run literals() = (1h, 0.25h, 65504h)
// run same(((1h, 2h), (3h, 4h))) = ((1h, 2h), (3h, 4h))
enable f16;
fn i_from_h(x: f16) -> i32 { return i32(x); }
fn u_from_h(x: f16) -> u32 { return u32(x); }
fn h_from_f(x: f32) -> f16 { return f16(x); }
fn f_from_h(x: f16) -> f32 { return f32(x); }
fn h_from_i(x: i32) -> f16 { return f16(x); }
fn h_from_u(x: u32) -> f16 { return f16(x); }
fn h_from_b(x: bool) -> f16 { return f16(x); }
fn b_from_h(x: f16) -> bool { return bool(x); }
fn vh_from_vu(x: vec2u) -> vec2h { return vec2h(x); }
fn vi_from_vh(x: vec3h) -> vec3i { return vec3i(x); }
fn mh_from_mf(m: mat2x2f) -> mat2x2h { return mat2x2h(m); }
fn mf_from_mh(m: mat2x3h) -> mat2x3f { return mat2x3f(m); }
fn with_abstract(x: f16) -> f16 { return x * 2 + 0.5; }
fn literals() -> vec3h { return vec3h(1h, 0.25h, 65504h); }
fn same(m: mat2x2h) -> mat2x2h { return mat2x2h(m); }
