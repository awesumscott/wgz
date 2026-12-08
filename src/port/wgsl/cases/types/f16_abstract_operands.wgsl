// expect: accept
// tint: reject  the oracle device lacks shader-f16
enable f16;
const a: f16 = 1;
const b: vec2h = vec2(1, 2.5);
fn f(x: f16) -> vec3h {
  let c = x * 2 + 0.5;
  let d: f16 = 3;
  return vec3h(c, d, a) + vec3(1, 2, 3) + b.x;
}
