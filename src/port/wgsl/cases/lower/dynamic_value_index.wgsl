// expect: accept
// run f(1u, 1) = 29.0
// run f(9u, 0) = 25.0
// run f(0u, 7) = 36.0
fn f(i: u32, j: i32) -> f32 {
	let arr = array<f32, 4>(1.0, 2.0, 3.0, 4.0);
	let m = mat3x3f(1.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 1.0);
	let v = vec3f(1.0, 2.0, 3.0);
	var var_arr = arr;
	let k = array(10, 20, 30)[j];
	return arr[i] + m[j].x + v[i] + var_arr[i] + f32(k) + arr[2];
}
