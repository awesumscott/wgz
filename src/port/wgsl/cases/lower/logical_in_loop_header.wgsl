// expect: accept
// run f(5u) = 3u ; calls = 6u
var<private> calls: u32;
fn tick(v: bool) -> bool {
	calls += 1u;
	return v;
}
fn f(n: u32) -> u32 {
	var s = 0u;
	for (var i = 0u; i < n && tick(true); i = select(i + 1u, i + 2u, tick(false) || i > 0u)) {
		s += 1u;
	}
	return s;
}
