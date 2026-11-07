// expect: accept
fn f(a: i32, b: i32) -> bool {
	let both = a > 0 && b > 0;
	let either = a < 0 || (b < 0 && a != b);
	return both || either;
}
