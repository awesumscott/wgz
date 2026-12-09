// expect: accept
// tint: reject  Tint has no 64-bit integers
// run add_i(9223372036854775806li, 1li) = 9223372036854775807li
// run add_i(9223372036854775807li, 1li) = -9223372036854775808li
// run sub_u(0lu, 1lu) = 18446744073709551615lu
// run mul_u(4294967296lu, 4294967296lu) = 0lu
// run mul_u(4294967295lu, 4294967297lu) = 18446744073709551615lu
// run mul_i(-3000000000li, 4li) = -12000000000li
// run div_i(-7li, 2li) = -3li
// run rem_i(-7li, 2li) = -1li
// run div_i(5li, 0li) = 5li
// run rem_i(5li, 0li) = 0li
// run div_i(-9223372036854775808li, -1li) = -9223372036854775808li
// run rem_i(-9223372036854775808li, -1li) = 0li
// run div_u(18446744073709551615lu, 3lu) = 6148914691236517205lu
// run rem_u(18446744073709551615lu, 10lu) = 5lu
// run div_u(7lu, 0lu) = 7lu
// run rem_u(7lu, 0lu) = 0lu
// run and_i(-1li, 4294967296li) = 4294967296li
// run or_u(4294967296lu, 1lu) = 4294967297lu
// run xor_u(18446744073709551615lu, 4294967295lu) = 18446744069414584320lu
// run shl_i(1li, 63u) = -9223372036854775808li
// run shl_i(3li, 65u) = 6li
// run shr_i(-16li, 2u) = -4li
// run shr_i(-16li, 66u) = -4li
// run shl_u(1lu, 64u) = 1lu
// run shl_u(18446744073709551615lu, 4u) = 18446744073709551600lu
// run shr_u(18446744073709551615lu, 60u) = 15lu
// run vshr((-8li, 8li), (1u, 65u)) = (-4li, 4li)
// run vshl((1lu, 1lu), (63u, 64u)) = (9223372036854775808lu, 1lu)
// run neg_i(5li) = -5li
// run neg_i(-9223372036854775807li) = 9223372036854775807li
// run cpl_i(0li) = -1li
// run cpl_u(0lu) = 18446744073709551615lu
// run neg_v((1li, -2li)) = (-1li, 2li)
// run lt_i(-1li, 0li) = true
// run lt_u(18446744073709551615lu, 0lu) = false
// run ge_u(5lu, 5lu) = true
// run gt_i(-9223372036854775808li, 9223372036854775807li) = false
// run eq_u(4294967296lu, 4294967296lu) = true
// run ne_i(4294967296li, 0li) = true
// run vadd((1lu, 2lu, 3lu), (4294967296lu, 1lu, 18446744073709551615lu)) = (4294967297lu, 3lu, 2lu)
// run vscale((1li, -2li), 3000000000li) = (3000000000li, -6000000000li)
// run sum_to(100000lu) = 5000050000lu
// run count_down(5000000000li) = 5000000000li
// run through_struct(7lu) = 28lu
enable wgz_shader_int64;
fn add_i(a: i64, b: i64) -> i64 { return a + b; }
fn sub_u(a: u64, b: u64) -> u64 { return a - b; }
fn mul_u(a: u64, b: u64) -> u64 { return a * b; }
fn mul_i(a: i64, b: i64) -> i64 { return a * b; }
fn div_i(a: i64, b: i64) -> i64 { return a / b; }
fn rem_i(a: i64, b: i64) -> i64 { return a % b; }
fn div_u(a: u64, b: u64) -> u64 { return a / b; }
fn rem_u(a: u64, b: u64) -> u64 { return a % b; }
fn and_i(a: i64, b: i64) -> i64 { return a & b; }
fn or_u(a: u64, b: u64) -> u64 { return a | b; }
fn xor_u(a: u64, b: u64) -> u64 { return a ^ b; }
fn shl_i(a: i64, s: u32) -> i64 { return a << s; }
fn shr_i(a: i64, s: u32) -> i64 { return a >> s; }
fn shl_u(a: u64, s: u32) -> u64 { return a << s; }
fn shr_u(a: u64, s: u32) -> u64 { return a >> s; }
fn vshr(a: vec2<i64>, s: vec2<u32>) -> vec2<i64> { return a >> s; }
fn vshl(a: vec2<u64>, s: vec2<u32>) -> vec2<u64> { return a << s; }
fn neg_i(a: i64) -> i64 { return -a; }
fn cpl_i(a: i64) -> i64 { return ~a; }
fn cpl_u(a: u64) -> u64 { return ~a; }
fn neg_v(a: vec2<i64>) -> vec2<i64> { return -a; }
fn lt_i(a: i64, b: i64) -> bool { return a < b; }
fn lt_u(a: u64, b: u64) -> bool { return a < b; }
fn ge_u(a: u64, b: u64) -> bool { return a >= b; }
fn gt_i(a: i64, b: i64) -> bool { return a > b; }
fn eq_u(a: u64, b: u64) -> bool { return a == b; }
fn ne_i(a: i64, b: i64) -> bool { return a != b; }
fn vadd(a: vec3<u64>, b: vec3<u64>) -> vec3<u64> { return a + b; }
fn vscale(a: vec2<i64>, k: i64) -> vec2<i64> { return a * k; }
fn sum_to(n: u64) -> u64 {
  var s = 0lu;
  for (var i = 1lu; i <= n; i++) { s += i; }
  return s;
}
fn count_down(n: i64) -> i64 {
  var left = n;
  var steps = 0li;
  for (var k = 0; k < 4; k++) {
    let take = min(left, 1250000000li);
    left -= take;
    steps += take;
  }
  return steps + left;
}
struct P { a: u64, b: i64 }
fn through_struct(x: u64) -> u64 {
  var p = P(x, i64(x) * 2li);
  p.a += u64(p.b) / 2lu;
  return p.a + u64(p.b);
}
