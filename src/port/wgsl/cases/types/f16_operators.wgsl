// expect: accept
// tint: reject  the oracle device lacks shader-f16
enable f16;
fn f(a: f16, b: vec3h, m: mat3x3h, n: mat2x3h) -> vec3h {
  let s = -a + a - a * a / a % a;
  let v = b + b - b * b / b % b + b * s + s * b - b / s;
  let c = vec3h(f16(a < s), f16(a <= s), f16(a > s)) + vec3h(f16(a >= s), f16(a == s), f16(a != s));
  let d = select(b, -b, b < c) + select(b, c, (b == c).x);
  let p = m * b + b * m + (m * m + m - m) * b + (m * 2h) * b + (2h * m) * b + n * vec2h(a, s) + n * (b * n);
  return v + c + d + p;
}
