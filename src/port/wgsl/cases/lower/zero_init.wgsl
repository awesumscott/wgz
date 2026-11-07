// expect: accept
// run f() = 1.5
struct S { a: f32, b: vec2<i32>, c: array<u32, 3> }
struct T { s: S, m: mat2x2f }
var<private> g: T;
var<private> h: f32 = 1.5;
fn f() -> f32 {
	var o: S;
	var t: T;
	var n: i32;
	for (var i = 0; i < 2; i++) {
		var inner: vec3f;
		inner.x += 1.0;
		n += i;
	}
	return o.a + t.m[1][0] + g.m[0].y + h;
}
