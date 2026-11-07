// expect: accept
fn f() {
	let a = 1;
	let b = 1.0;
	let c: f32 = 1;
	let d = a + 1;
	let e = 1 + b;
	var g = 1u;
	g = g + 1;
	let h: u32 = 1 + 2;
	let i = vec3(1, 2, 3);
	let j: vec3f = vec3(1, 2, 3);
	var k = array(1, 2, 3);
	let l = k[1] + 1;
}
