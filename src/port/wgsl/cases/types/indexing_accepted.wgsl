// expect: accept
var<private> a: array<vec4f, 4>;
fn f(i: u32, j: i32) -> f32 {
	var m = mat3x3f();
	let c = m[i][j];
	let d = m[2][1];
	let e = a[i].x + a[0][j] + a[3].w;
	let g = array(1, 2, 3)[2u];
	let h = vec3f(1)[i];
	return c + d + e + f32(g) + h;
}
