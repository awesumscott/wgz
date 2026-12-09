// expect: accept
// An abstract integer converts to f32 with one rounding. 18014399583223809 is 2^54 + 2^30 + 1, just above the halfway point
// between the f32 values 2^54 and 2^54 + 2^31; rounded through f64 first it lands on the halfway point and ties to 2^54. Each
// function gives the distance from 2^54 (18014398509481984.0), 2^31 for one rounding and 0 for two.
// run big() = 2147483648.0
// run typed() = 2147483648.0
// run vector() = 2147483648.0
fn big() -> f32 { return f32(18014399583223809) - 18014398509481984.0; }
fn typed() -> f32 {
	const x: f32 = 18014399583223809;
	return x - 18014398509481984.0;
}
fn vector() -> f32 { return vec2f(18014399583223809).y - 18014398509481984.0; }
