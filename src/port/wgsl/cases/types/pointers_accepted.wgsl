// expect: accept
struct S { a: array<f32, 2> }
var<private> g: S;
fn f() {
	var v = 1;
	var a: array<f32, 3>;
	let p = &v;
	let q = &a;
	let r = &a[1];
	let s = &g.a;
	let t = *p + 1;
	let u = (*q)[2] + q[1] + *r + (*s)[0];
}
