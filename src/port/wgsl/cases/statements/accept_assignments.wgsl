// expect: accept
struct S { a: f32, b: vec2f, c: array<u32, 2> }
@group(0) @binding(0) var<storage, read_write> out: array<u32>;
fn f(i: u32) {
  var x = 1;
  x = 2;
  x += 3;
  x -= 1;
  x *= 2;
  x /= 2;
  x %= 3;
  x <<= 1u;
  x >>= 1u;
  x &= 7;
  x |= 1;
  x ^= 2;
  x++;
  x--;
  (x) = 4;
  var v = vec3f();
  v.x = 1.0;
  v.y += 2;
  v.z *= 2.0;
  v *= 2.0;
  v += vec3f(1.0);
  v[i % 3u] = 1;
  var m = mat2x2f();
  m *= m;
  m[1].x = 0.5;
  var s: S;
  s.a = 1;
  s.b.y = 2;
  s.c[1]++;
  s = S(1, vec2f(), array(1u, 2u));
  var u = 1u;
  u = 1;
  u += 1;
  var b = true;
  b = b && false;
  var w = vec2f();
  w *= m;
  let p = &x;
  *p = 5;
  (*p)++;
  out[i] = 1u;
  out[i + 1u] += 2u;
  out[0]++;
}
