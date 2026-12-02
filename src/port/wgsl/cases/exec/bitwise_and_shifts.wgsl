// expect: accept
// run and_i(-1, 12) = 12
// run or_i(-16, 3) = -13
// run xor_i(-1, 5) = -6
// run and_u(4294967295u, 255u) = 255u
// run or_u(240u, 15u) = 255u
// run xor_u(255u, 15u) = 240u
// run vxor((1u, 2u, 3u), (3u, 3u, 3u)) = (2u, 1u, 0u)
// run vand_i((-1, 6), (5, 3)) = (5, 2)
// run and_b(true, false) = false
// run and_b(true, true) = true
// run or_b(false, true) = true
// run or_b(false, false) = false
// run vand_b((true, true), (true, false)) = (true, false)
// run vor_b((false, false), (true, false)) = (true, false)
// run shl_i(1, 31u) = -2147483648
// run shl_i(3, 33u) = 6
// run shl_i(-1, 4u) = -16
// run shr_i(-16, 2u) = -4
// run shr_i(-16, 34u) = -4
// run shr_i(1073741824, 30u) = 1
// run shl_u(1u, 32u) = 1u
// run shl_u(4294967295u, 4u) = 4294967280u
// run shr_u(4294967295u, 28u) = 15u
// run shr_u(256u, 40u) = 1u
// run vshr((-8, 8), (1u, 33u)) = (-4, 4)
// run vshl((1u, 1u), (31u, 64u)) = (2147483648u, 1u)
// run const_shift(5) = 80
fn and_i(a: i32, b: i32) -> i32 { return a & b; }
fn or_i(a: i32, b: i32) -> i32 { return a | b; }
fn xor_i(a: i32, b: i32) -> i32 { return a ^ b; }
fn and_u(a: u32, b: u32) -> u32 { return a & b; }
fn or_u(a: u32, b: u32) -> u32 { return a | b; }
fn xor_u(a: u32, b: u32) -> u32 { return a ^ b; }
fn vxor(a: vec3<u32>, b: vec3<u32>) -> vec3<u32> { return a ^ b; }
fn vand_i(a: vec2<i32>, b: vec2<i32>) -> vec2<i32> { return a & b; }
fn and_b(a: bool, b: bool) -> bool { return a & b; }
fn or_b(a: bool, b: bool) -> bool { return a | b; }
fn vand_b(a: vec2<bool>, b: vec2<bool>) -> vec2<bool> { return a & b; }
fn vor_b(a: vec2<bool>, b: vec2<bool>) -> vec2<bool> { return a | b; }
fn shl_i(a: i32, s: u32) -> i32 { return a << s; }
fn shr_i(a: i32, s: u32) -> i32 { return a >> s; }
fn shl_u(a: u32, s: u32) -> u32 { return a << s; }
fn shr_u(a: u32, s: u32) -> u32 { return a >> s; }
fn vshr(a: vec2<i32>, s: vec2<u32>) -> vec2<i32> { return a >> s; }
fn vshl(a: vec2<u32>, s: vec2<u32>) -> vec2<u32> { return a << s; }
fn const_shift(a: i32) -> i32 { return a << 4u; }
