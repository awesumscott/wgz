// expect: accept
fn f(c: f32, x: vec3f) {
  let a = cos(c) + cosh(c) + exp(c) + floor(c) + fract(c) + inverseSqrt(c) + log(c) + round(c) + sin(c) + sqrt(c);
  let b = cos(x) + cosh(x) + exp(x) + floor(x) + fract(x) + inverseSqrt(x) + log(x) + round(x) + sin(x) + sqrt(x);
}
