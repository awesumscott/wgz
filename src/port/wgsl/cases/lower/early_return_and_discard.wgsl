// expect: accept
// run f(5) = 1
// run f(-9) = -1
// run f(0) = 0
// run g(7) =
fn f(a: i32) -> i32 {
	if (a > 0) { return 1; } else if (a < -5) { return -1; } else { return 0; }
}
fn g(a: i32) {
	if (a > 3) { return; }
	return;
}
@fragment fn fs(@location(0) v: f32) -> @location(0) vec4f {
	if (v < 0.0) { discard; }
	{
		return vec4f(f32(f(1)));
	}
}
