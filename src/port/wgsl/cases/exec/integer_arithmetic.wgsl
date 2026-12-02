// expect: accept
// run add_i(2147483647, 1) = -2147483648
// run add_i(-5, 3) = -2
// run sub_i(-2147483648, 1) = 2147483647
// run mul_i(65536, 65536) = 0
// run mul_i(-7, 6) = -42
// run div_i(7, -2) = -3
// run div_i(-7, 2) = -3
// run div_i(7, 0) = 7
// run div_i(-2147483648, -1) = -2147483648
// run rem_i(7, -2) = 1
// run rem_i(-7, 2) = -1
// run rem_i(7, 0) = 0
// run rem_i(-2147483648, -1) = 0
// run add_u(4294967295u, 2u) = 1u
// run sub_u(0u, 1u) = 4294967295u
// run mul_u(4294967295u, 3u) = 4294967293u
// run div_u(7u, 2u) = 3u
// run div_u(7u, 0u) = 7u
// run rem_u(7u, 3u) = 1u
// run rem_u(7u, 0u) = 0u
// run vadd((1, -2, 3), (10, 20, -30)) = (11, 18, -27)
// run vsub((5, 5), (7, -7)) = (-2, 12)
// run vmul((3u, 4u, 5u, 6u), (2u, 2u, 2u, 4294967295u)) = (6u, 8u, 10u, 4294967290u)
// run vdiv((7u, 8u), (2u, 0u)) = (3u, 8u)
// run vdiv_i((-2147483648, 9, -9), (-1, 0, 4)) = (-2147483648, 9, -2)
// run vrem((-7, 7, -2147483648), (2, 0, -1)) = (-1, 0, 0)
// run vrem_u((7u, 7u), (4u, 0u)) = (3u, 0u)
fn add_i(a: i32, b: i32) -> i32 { return a + b; }
fn sub_i(a: i32, b: i32) -> i32 { return a - b; }
fn mul_i(a: i32, b: i32) -> i32 { return a * b; }
fn div_i(a: i32, b: i32) -> i32 { return a / b; }
fn rem_i(a: i32, b: i32) -> i32 { return a % b; }
fn add_u(a: u32, b: u32) -> u32 { return a + b; }
fn sub_u(a: u32, b: u32) -> u32 { return a - b; }
fn mul_u(a: u32, b: u32) -> u32 { return a * b; }
fn div_u(a: u32, b: u32) -> u32 { return a / b; }
fn rem_u(a: u32, b: u32) -> u32 { return a % b; }
fn vadd(a: vec3<i32>, b: vec3<i32>) -> vec3<i32> { return a + b; }
fn vsub(a: vec2<i32>, b: vec2<i32>) -> vec2<i32> { return a - b; }
fn vmul(a: vec4<u32>, b: vec4<u32>) -> vec4<u32> { return a * b; }
fn vdiv(a: vec2<u32>, b: vec2<u32>) -> vec2<u32> { return a / b; }
fn vdiv_i(a: vec3<i32>, b: vec3<i32>) -> vec3<i32> { return a / b; }
fn vrem(a: vec3<i32>, b: vec3<i32>) -> vec3<i32> { return a % b; }
fn vrem_u(a: vec2<u32>, b: vec2<u32>) -> vec2<u32> { return a % b; }
