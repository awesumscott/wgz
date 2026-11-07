// expect: accept
// run pick_array(1) = 20u
// run pick_array(7) = 30u
// run pick_array(-1) = 30u
// run pick_vector(5u) = 3.0
// run pick_vector_value(9u) = 3.0
// run pick_matrix(9u) = (3.0, 4.0)
// run store_array(40u) = 5u
fn pick_array(i: i32) -> u32 {
	var a = array<u32, 3>(10u, 20u, 30u);
	return a[i];
}
fn pick_vector(i: u32) -> f32 {
	var v = vec3f(1.0, 2.0, 3.0);
	return v[i];
}
fn pick_vector_value(i: u32) -> f32 {
	let v = vec3f(1.0, 2.0, 3.0);
	return v[i];
}
fn pick_matrix(i: u32) -> vec2f {
	var m = mat2x2f(1.0, 2.0, 3.0, 4.0);
	return m[i];
}
fn store_array(i: u32) -> u32 {
	var a = array<u32, 3>();
	a[i] = 5u;
	return a[2];
}
