// expect: accept
// run div(7, 2) = 3
// run div(7, 0) = 7
// run div(-2147483648, -1) = -2147483648
// run rem(7, 0) = 0
// run rem(-2147483648, -1) = 0
// run rem(-7, 2) = -1
// run udiv(7u, 0u) = 7u
// run urem(7u, 0u) = 0u
// run udiv(7u, 2u) = 3u
// run vdiv((8, 9), (0, 3)) = (8, 3)
// run compound(10, 0) = 0
// run compound(10, 3) = 3
// run by_constant(9) = 3
// run by_minus_one(5) = -5
fn div(a: i32, b: i32) -> i32 { return a / b; }
fn rem(a: i32, b: i32) -> i32 { return a % b; }
fn udiv(a: u32, b: u32) -> u32 { return a / b; }
fn urem(a: u32, b: u32) -> u32 { return a % b; }
fn vdiv(a: vec2i, b: vec2i) -> vec2i { return a / b; }
fn compound(a: i32, b: i32) -> i32 {
	var x = a;
	x /= b;
	x %= b + 1;
	return x;
}
fn by_constant(a: i32) -> i32 { return a / 3; }
fn by_minus_one(a: i32) -> i32 { return a / -1; }
