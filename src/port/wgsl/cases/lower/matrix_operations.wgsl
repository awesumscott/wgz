// expect: accept
// global u = ((1.0, 2.0), (3.0, 4.0))
// run add(((1.0, 2.0), (3.0, 4.0)), ((10.0, 20.0), (30.0, 40.0))) = ((11.0, 22.0), (33.0, 44.0))
// run sub(((1.0, 2.0), (3.0, 4.0)), ((10.0, 20.0), (30.0, 40.0))) = ((-9.0, -18.0), (-27.0, -36.0))
// run mat_vec(((1.0, 2.0), (3.0, 4.0)), (10.0, 100.0)) = (310.0, 420.0)
// run vec_mat((10.0, 100.0), ((1.0, 2.0), (3.0, 4.0))) = (210.0, 430.0)
// run mat_mat(((1.0, 2.0), (3.0, 4.0)), ((5.0, 6.0), (7.0, 8.0))) = ((23.0, 34.0), (31.0, 46.0))
// run scaled(((1.0, 2.0), (3.0, 4.0))) = ((2.0, 4.0), (6.0, 8.0))
// run fill(1.0, 2.0, 3.0, 4.0) = ((1.0, 2.0), (3.0, 4.0))
// run rect() = 54.0
// run column(1u) = (3.0, 4.0)
// run column(5u) = (3.0, 4.0)
// run column_of_uniform(1u) = (3.0, 4.0)
@group(0) @binding(0) var<uniform> u: mat2x2f;
fn add(a: mat2x2f, b: mat2x2f) -> mat2x2f { return a + b; }
fn sub(a: mat2x2f, b: mat2x2f) -> mat2x2f { return a - b; }
fn mat_vec(a: mat2x2f, v: vec2f) -> vec2f { return a * v; }
fn vec_mat(v: vec2f, a: mat2x2f) -> vec2f { return v * a; }
fn mat_mat(a: mat2x2f, b: mat2x2f) -> mat2x2f { return a * b; }
fn scaled(a: mat2x2f) -> mat2x2f { return 2.0 * a; }
fn fill(a: f32, b: f32, c: f32, d: f32) -> mat2x2f { return mat2x2f(a, b, c, d); }
fn rect() -> f32 {
	let m = mat3x2f(1.0, 2.0, 3.0, 4.0, 5.0, 6.0);
	return m[2].x * 10.0 + m[1].y;
}
fn column(i: u32) -> vec2f {
	let m = u;
	return m[i];
}
fn column_of_uniform(i: u32) -> vec2f { return u[i]; }
