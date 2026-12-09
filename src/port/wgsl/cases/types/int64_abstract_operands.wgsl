// expect: accept
// tint: reject  Tint has no 64-bit integers
enable wgz_shader_int64;
fn f(x: i64, p: u64) -> i64 {
  let a: i64 = 5;
  let b: u64 = 5;
  let c = x + 1;
  let d = p * 2;
  return a + c + i64(b + d);
}
