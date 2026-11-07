// expect: reject 6:25 'textureSample' must only be called from uniform control flow
// naga: accept  naga has no uniformity analysis
@group(0) @binding(0) var t: texture_2d<f32>;
@group(0) @binding(1) var s: sampler;
fn g(v: f32) -> vec4f {
  if (v > 0.0) { return textureSample(t, s, vec2f(0.5)); }
  return vec4f(0);
}
fn h(w: f32) -> vec4f { return g(w); }
@fragment fn fs(@location(0) a: f32) -> @location(0) vec4f {
  return h(a);
}
