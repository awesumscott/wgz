// expect: accept
// run f(1, 1) = true
// run f(1, 0) = false
// run f(-1, 0) = true
// run f(0, -1) = true
fn f(a: i32, b: i32) -> bool {
	let both = a > 0 && b > 0;
	let either = a < 0 || (b < 0 && a != b);
	return both || either;
}
