// expect: accept
// run f(2.0, 3) = 25.0
struct S { a: f32, b: vec2f }
fn f(x: f32, y: i32) -> f32 {
	let a = vec2f(x);
	let b = vec3f(a, x);
	let c = vec4f(x, b);
	let d = mat2x2f(a, vec2f(f32(y), x));
	let e = mat2x2f(x, x, x, x);
	let g = S(x, a);
	let h = array<vec2f, 2>(a, a + 1.0);
	let i = vec2i(vec2f(x));
	let j = u32(y) + u32(x);
	let k = f32(y) + f32(true);
	let l = bool(y);
	return b.z + c.w + d[0].x + e[1].y + g.b.x + h[1].y + f32(i.x) + f32(j) + k + f32(l);
}
