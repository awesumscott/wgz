// expect: accept
@group(0) @binding(0) var t: texture_2d<f32>;
@group(0) @binding(1) var s: sampler;
const O = vec2i(1, 2);
fn f() {
  const L = vec2i(-8, 7);
  let a = textureSampleLevel(t, s, vec2f(0), 0.0, O);
  let b = textureSampleLevel(t, s, vec2f(0), 0.0, L);
  let c = textureSampleLevel(t, s, vec2f(0), 0.0, vec2i(1, 1) + vec2i(2));
}
