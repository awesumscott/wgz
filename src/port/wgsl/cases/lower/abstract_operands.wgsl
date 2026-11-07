// expect: accept
fn f(x: f32, i: i32) -> f32 {
	let a = x + 1;
	let b = 2 * x;
	var c = 4;
	c = c + 1;
	let d = f32(1 << 3) + 1e2 + x;
	let e = array(1.5, 2.5)[i];
	let sel = select(1, 2, i > 0);
	return a + b + f32(c) + d + e + f32(sel) + pow(x, 2) + max(x, 0);
}
