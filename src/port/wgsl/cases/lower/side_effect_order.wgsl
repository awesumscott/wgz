// expect: accept
// run assign() = ; t = 12u ; a = (0u, 0u, 9u, 0u)
// run compound() = ; t = 1u ; a = (7u, 0u, 0u, 0u)
// run cond() = true ; t = 31u
// run cond2() = true ; t = 32u
var<private> t: u32;
var<private> a: array<u32, 4>;
fn f() -> u32 { t = t * 10u + 1u; return 2u; }
fn g() -> u32 { t = t * 10u + 2u; return 9u; }
fn h() -> u32 { t = t * 10u + 3u; return 1u; }
fn assign() { a[f()] = g(); }
fn compound() {
	var x = 5u;
	x += f();
	a[0] = x;
}
fn cond() -> bool { return (h() > 0u && f() > 0u) || g() > 0u; }
fn cond2() -> bool { return (h() > 5u && f() > 0u) || g() > 0u; }
