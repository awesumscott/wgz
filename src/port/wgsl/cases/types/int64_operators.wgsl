// expect: accept
// tint: reject  Tint has no 64-bit integers
enable wgz_shader_int64;
var<private> a: i64 = 5li;
var<private> b: u64 = 7lu;
fn f(x: i64, y: i64, p: u64, q: u64, v: vec2<i64>, w: vec3<u64>) {
  let s = x + y * x - y / x % y;
  let t = p + q * p - q / p % q;
  let c = (x < y && p >= q) || x == y || p != q;
  let d = -x;
  let e = ~x ^ ((x & y) | y);
  let g = ~p ^ ((p & q) | q);
  let h = (x << 3u) >> 1u;
  let i = (p << 3u) >> 1u;
  let j = v + v * v;
  let k = w ^ w;
  let l = v << vec2u(1u, 2u);
  let m = v * 2li;
  let n = 3lu + w;
  a = x;
  b = p;
  a += 1li;
  b |= 1lu;
}
