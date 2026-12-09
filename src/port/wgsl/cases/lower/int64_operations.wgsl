// expect: accept
// tint: reject  Tint has no 64-bit integers
enable wgz_shader_int64;
fn guarded(a: i64, b: i64, p: u64, q: u64) -> i64 { return a / b + a % b + i64(p / q) + i64(p % q); }
fn shifts(a: i64, p: u64, s: u32) -> u64 { return u64(a << s) ^ (p >> s) ^ (p << 3u); }
fn from_float(x: f32, v: vec2f) -> vec2<i64> { return vec2<i64>(i64(x), i64(u64(v.x))) + vec2<i64>(v); }
fn widths(a: i32, b: u32, c: i64, d: u64) -> vec4<u64> { return vec4<u64>(u64(a), u64(b), u64(c), d) + vec4<u64>(u64(i32(c)), u64(u32(d)), 0lu, 0lu); }
fn count(n: u64) -> u64 {
  var i = 0lu;
  for (var k = 1li; k < 5li; k++) { i += u64(k); }
  return i + n;
}
