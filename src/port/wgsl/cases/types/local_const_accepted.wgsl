// expect: accept
fn f() {
	const a = 1;
	const b = a + 2;
	const c: u32 = b;
	const d = vec2(a, b);
	const e = d.y * 2;
	var arr: array<f32, e>;
	let g = arr[b];
	var v: vec2f;
	v.x = a;
}
