// expect: accept
// tint: reject  Tint has no 64-bit integers
// run abs_i(-5li) = 5li
// run abs_i(5000000000li) = 5000000000li
// run abs_i(-5000000000li) = 5000000000li
// run abs_u(5lu) = 5lu
// run min_i(-3li, 2li) = -3li
// run min_i(-5000000000li, 2li) = -5000000000li
// run max_u(18446744073709551615lu, 1lu) = 18446744073709551615lu
// run max_u(4294967296lu, 4294967295lu) = 4294967296lu
// run clamp_i(10li, -2li, 4li) = 4li
// run clamp_i(-5000000000li, -2li, 4li) = -2li
// run clamp_u(0lu, 1lu, 9lu) = 1lu
// run clamp_u(40000000000lu, 1lu, 50000000000lu) = 40000000000lu
// run select_u(1lu, 8lu, true) = 8lu
// run select_i(1li, 8li, false) = 1li
// run vselect((1li, 2li), (3li, 4li), (true, false)) = (3li, 2li)
// run dot_u((1lu, 2lu), (3lu, 4lu)) = 11lu
// run dot_i((4294967296li, -2li, 1li), (2li, 3li, 5li)) = 8589934591li
// run vmax((1li, 5li), (3li, 2li)) = (3li, 5li)
// run vabs((-1li, 2li, -4294967296li)) = (1li, 2li, 4294967296li)
enable wgz_shader_int64;
fn abs_i(a: i64) -> i64 { return abs(a); }
fn abs_u(a: u64) -> u64 { return abs(a); }
fn min_i(a: i64, b: i64) -> i64 { return min(a, b); }
fn max_u(a: u64, b: u64) -> u64 { return max(a, b); }
fn clamp_i(a: i64, lo: i64, hi: i64) -> i64 { return clamp(a, lo, hi); }
fn clamp_u(a: u64, lo: u64, hi: u64) -> u64 { return clamp(a, lo, hi); }
fn select_u(a: u64, b: u64, c: bool) -> u64 { return select(a, b, c); }
fn select_i(a: i64, b: i64, c: bool) -> i64 { return select(a, b, c); }
fn vselect(a: vec2<i64>, b: vec2<i64>, c: vec2<bool>) -> vec2<i64> { return select(a, b, c); }
fn dot_u(a: vec2<u64>, b: vec2<u64>) -> u64 { return dot(a, b); }
fn dot_i(a: vec3<i64>, b: vec3<i64>) -> i64 { return dot(a, b); }
fn vmax(a: vec2<i64>, b: vec2<i64>) -> vec2<i64> { return max(a, b); }
fn vabs(a: vec3<i64>) -> vec3<i64> { return abs(a); }
