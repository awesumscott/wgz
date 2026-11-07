// expect: accept
fn f(i: u32, j: i32) -> f32 {
	let arr = array<f32, 4>(1.0, 2.0, 3.0, 4.0);
	let m = mat3x3f(1.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 1.0);
	let v = vec3f(1.0, 2.0, 3.0);
	var var_arr = arr;
	let k = array(10, 20, 30)[j];
	return arr[i] + m[j].x + v[i] + var_arr[i] + f32(k) + arr[2];
}
