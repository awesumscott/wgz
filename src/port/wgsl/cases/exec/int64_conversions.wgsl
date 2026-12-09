// expect: accept
// tint: reject  Tint has no 64-bit integers
// run i64_from_i32(-5) = -5li
// run i64_from_u32(4294967295u) = 4294967295li
// run u64_from_i32(-1) = 18446744073709551615lu
// run u64_from_u32(4294967295u) = 4294967295lu
// run i32_from_i64(4294967297li) = 1
// run i32_from_i64(-4294967297li) = -1
// run u32_from_i64(-1li) = 4294967295u
// run i32_from_u64(18446744073709551615lu) = -1
// run u32_from_u64(4294967296lu) = 0u
// run u32_from_u64(4294967301lu) = 5u
// run u64_from_i64(-1li) = 18446744073709551615lu
// run i64_from_u64(9223372036854775808lu) = -9223372036854775808li
// run f32_from_i64(-3li) = -3.0
// run f32_from_i64(-9223372036854775807li) = -9223372036854775808.0
// run f32_from_u64(4294967296lu) = 4294967296.0
// run f32_from_u64(18446744073709551615lu) = 18446744073709551616.0
// run i64_from_f32(-1.5) = -1li
// run i64_from_f32(3.0e9) = 3000000000li
// run i64_from_f32(1.0e30) = 9223372036854775807li
// run i64_from_f32(-1.0e30) = -9223372036854775808li
// run i64_from_f32(inf) = 9223372036854775807li
// run u64_from_f32(-5.0) = 0lu
// run u64_from_f32(3.5) = 3lu
// run u64_from_f32(1.0e12) = 999999995904lu
// run u64_from_f32(1.0e30) = 18446744073709551615lu
// run bool_from_i64(0li) = false
// run bool_from_i64(4294967296li) = true
// run bool_from_u64(5lu) = true
// run i64_from_bool(true) = 1li
// run u64_from_bool(false) = 0lu
// run v_i64_from_i32((-1, 2)) = (-1li, 2li)
// run v_u64_from_f32((1.5, 2.5)) = (1lu, 2lu)
// run v_i32_from_u64((4294967297lu, 18446744073709551615lu)) = (1, -1)
// run abstract_to_wide(0) = 5000000000li
enable wgz_shader_int64;
fn i64_from_i32(x: i32) -> i64 { return i64(x); }
fn i64_from_u32(x: u32) -> i64 { return i64(x); }
fn u64_from_i32(x: i32) -> u64 { return u64(x); }
fn u64_from_u32(x: u32) -> u64 { return u64(x); }
fn i32_from_i64(x: i64) -> i32 { return i32(x); }
fn u32_from_i64(x: i64) -> u32 { return u32(x); }
fn i32_from_u64(x: u64) -> i32 { return i32(x); }
fn u32_from_u64(x: u64) -> u32 { return u32(x); }
fn u64_from_i64(x: i64) -> u64 { return u64(x); }
fn i64_from_u64(x: u64) -> i64 { return i64(x); }
fn f32_from_i64(x: i64) -> f32 { return f32(x); }
fn f32_from_u64(x: u64) -> f32 { return f32(x); }
fn i64_from_f32(x: f32) -> i64 { return i64(x); }
fn u64_from_f32(x: f32) -> u64 { return u64(x); }
fn bool_from_i64(x: i64) -> bool { return bool(x); }
fn bool_from_u64(x: u64) -> bool { return bool(x); }
fn i64_from_bool(x: bool) -> i64 { return i64(x); }
fn u64_from_bool(x: bool) -> u64 { return u64(x); }
fn v_i64_from_i32(x: vec2<i32>) -> vec2<i64> { return vec2<i64>(x); }
fn v_u64_from_f32(x: vec2<f32>) -> vec2<u64> { return vec2<u64>(x); }
fn v_i32_from_u64(x: vec2<u64>) -> vec2<i32> { return vec2<i32>(x); }
fn abstract_to_wide(x: i32) -> i64 { let a: i64 = 5000000000; return a + i64(x); }
