// expect: accept
// run abs_i(-5) = 5
// run abs_i(-2147483648) = -2147483648
// run abs_u(7u) = 7u
// run vabs_i((-1, 2, -3)) = (1, 2, 3)
// run vabs_u((0u, 4294967295u)) = (0u, 4294967295u)
// run min_i(-3, 2) = -3
// run max_i(-3, 2) = 2
// run min_u(4294967295u, 1u) = 1u
// run max_u(4294967295u, 1u) = 4294967295u
// run vmin_u((1u, 9u), (5u, 5u)) = (1u, 5u)
// run vmax_i((1, -9), (-5, 5)) = (1, 5)
// run vmin_i((1, -9), (-5, 5)) = (-5, -9)
// run vmax_u((1u, 9u), (5u, 5u)) = (5u, 9u)
// run clamp_i(-10, -5, 5) = -5
// run clamp_i(3, 5, -5) = -5
// run clamp_u(10u, 2u, 8u) = 8u
// run vclamp_i((-10, 0, 10), (-5, -5, -5), (5, 5, 5)) = (-5, 0, 5)
// run vclamp_u((0u, 5u, 10u), (2u, 2u, 2u), (8u, 8u, 8u)) = (2u, 5u, 8u)
// run dot_i((1, -2, 3), (4, 5, -6)) = -24
// run dot_u((1u, 2u), (3u, 4u)) = 11u
// run dot_i4((1, 1, 1, 1), (2147483647, 1, 0, 0)) = -2147483648
fn abs_i(a: i32) -> i32 { return abs(a); }
fn abs_u(a: u32) -> u32 { return abs(a); }
fn vabs_i(a: vec3<i32>) -> vec3<i32> { return abs(a); }
fn vabs_u(a: vec2<u32>) -> vec2<u32> { return abs(a); }
fn min_i(a: i32, b: i32) -> i32 { return min(a, b); }
fn max_i(a: i32, b: i32) -> i32 { return max(a, b); }
fn min_u(a: u32, b: u32) -> u32 { return min(a, b); }
fn max_u(a: u32, b: u32) -> u32 { return max(a, b); }
fn vmin_u(a: vec2<u32>, b: vec2<u32>) -> vec2<u32> { return min(a, b); }
fn vmax_i(a: vec2<i32>, b: vec2<i32>) -> vec2<i32> { return max(a, b); }
fn vmin_i(a: vec2<i32>, b: vec2<i32>) -> vec2<i32> { return min(a, b); }
fn vmax_u(a: vec2<u32>, b: vec2<u32>) -> vec2<u32> { return max(a, b); }
fn clamp_i(e: i32, lo: i32, hi: i32) -> i32 { return clamp(e, lo, hi); }
fn clamp_u(e: u32, lo: u32, hi: u32) -> u32 { return clamp(e, lo, hi); }
fn vclamp_i(e: vec3<i32>, lo: vec3<i32>, hi: vec3<i32>) -> vec3<i32> { return clamp(e, lo, hi); }
fn vclamp_u(e: vec3<u32>, lo: vec3<u32>, hi: vec3<u32>) -> vec3<u32> { return clamp(e, lo, hi); }
fn dot_i(a: vec3<i32>, b: vec3<i32>) -> i32 { return dot(a, b); }
fn dot_u(a: vec2<u32>, b: vec2<u32>) -> u32 { return dot(a, b); }
fn dot_i4(a: vec4<i32>, b: vec4<i32>) -> i32 { return dot(a, b); }
