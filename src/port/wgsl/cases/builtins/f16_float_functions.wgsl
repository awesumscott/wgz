// expect: accept
// tint: reject  the oracle device lacks shader-f16
enable f16;
fn f(a: f16, b: vec3h, c: vec2h) -> f16 {
  let s = abs(a) + atan2(a, a) + clamp(a, 0h, 1h) + cos(a) + cosh(a) + exp(a) + floor(a) + fract(a) + inverseSqrt(a) + log(a)
    + max(a, 1) + min(a, 1.5) + mix(a, a, 0.5) + pow(a, 2) + round(a) + sin(a) + smoothstep(0, 1, a) + sqrt(a) + step(0.5, a);
  let v = cross(b, b) + normalize(b) + reflect(b, b) + mix(b, b, a) + select(b, b, true) + abs(b) + step(b, b);
  return s + dot(b, v) + length(v) + length(a) + dot(c, c);
}
