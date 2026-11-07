// expect: accept
// run shl(1u, 33u) = 2u
// run shl(1u, 4u) = 16u
// run shr(-8, 34u) = -2
// run vshl((1u, 1u), (32u, 3u)) = (1u, 8u)
// run by_constant(3u) = 24u
fn shl(a: u32, n: u32) -> u32 { return a << n; }
fn shr(a: i32, n: u32) -> i32 { return a >> n; }
fn vshl(a: vec2u, n: vec2u) -> vec2u { return a << n; }
fn by_constant(a: u32) -> u32 { return a << 3u; }
