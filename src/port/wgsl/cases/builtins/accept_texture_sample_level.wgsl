// expect: accept
@group(0) @binding(0) var t: texture_2d<f32>;
@group(0) @binding(1) var s: sampler;
fn f() {
  let a = textureSampleLevel(t, s, vec2f(0), 1.0);
  let b = textureSampleLevel(t, s, vec2f(0), 1);
  let c = textureSampleLevel(t, s, vec2f(0), 1.0, vec2i(7, -8));
  let d = textureSampleLevel(t, s, vec2f(0), 0, vec2(0, 1));
}
