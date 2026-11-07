// expect: accept
const K: f32 = 2.5;
const V = vec2f(1.0, K) * 2;
fn f(a: f32) -> f32 {
	let x = a + K;
	let y = x * x;
	const c = 3;
	return y + f32(c) + V.y;
}
