// expect: accept
// run arr(1u) = 20.0
// run arr(9u) = 40.0
// run arr_i(-1) = 40.0
// run arr_i(2) = 30.0
// run arr_param((1u, 2u, 3u), 2u) = 3u
// run arr_param((1u, 2u, 3u), 5u) = 3u
// run mat_col(((1.0, 2.0), (3.0, 4.0), (5.0, 6.0)), 2u) = (5.0, 6.0)
// run mat_col(((1.0, 2.0), (3.0, 4.0), (5.0, 6.0)), 7u) = (5.0, 6.0)
// run mat_elem(((1.0, 2.0), (3.0, 4.0), (5.0, 6.0)), 1u, 1u) = 4.0
// run vec_dyn((1.0, 2.0, 3.0, 4.0), 3u) = 4.0
// run vec_dyn((1.0, 2.0, 3.0, 4.0), 10u) = 4.0
// run struct_arr(((1.0, 7u), (2.0, 9u)), 1u) = 9u
// run nested(((1, 2), (3, 4)), 1u, 0u) = 3
// run nested(((1, 2), (3, 4)), 0u, 8u) = 2
struct P { a: f32, b: u32 }
fn arr(i: u32) -> f32 {
	let a = array<f32, 4>(10.0, 20.0, 30.0, 40.0);
	return a[i];
}
fn arr_i(i: i32) -> f32 {
	let a = array<f32, 4>(10.0, 20.0, 30.0, 40.0);
	return a[i];
}
fn arr_param(a: array<u32, 3>, i: u32) -> u32 { return a[i]; }
fn mat_col(m: mat3x2f, i: u32) -> vec2f { return m[i]; }
fn mat_elem(m: mat3x2f, i: u32, j: u32) -> f32 { return m[i][j]; }
fn vec_dyn(v: vec4f, i: u32) -> f32 { return v[i]; }
fn struct_arr(ps: array<P, 2>, i: u32) -> u32 { return ps[i].b; }
fn nested(a: array<array<i32, 2>, 2>, i: u32, j: u32) -> i32 { return a[i][j]; }
