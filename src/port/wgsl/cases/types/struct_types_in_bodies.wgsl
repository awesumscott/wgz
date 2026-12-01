// expect: accept
struct S { a: f32, b: vec2<i32> }
struct T { s: S, c: array<S, 2> }
var<private> t: T;
fn f() -> f32 {
	var l: T;
	l.s.a = 1.0;
	l.c[1].b.x = 2;
	return l.s.a + t.c[0].a + f32(l.c[1].b.y);
}
