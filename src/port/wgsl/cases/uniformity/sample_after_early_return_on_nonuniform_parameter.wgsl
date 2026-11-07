// expect: reject 7:10 'textureSample' must only be called from uniform control flow
// naga: accept  naga has no uniformity analysis
@group(0) @binding(0) var t: texture_2d<f32>;
@group(0) @binding(1) var s: sampler;
fn f(x: f32) -> vec4f {
  if (x > 0.0) { return vec4f(1); }
  return textureSample(t, s, vec2f(0.5));
}
@fragment fn fs(@location(0) a: f32) -> @location(0) vec4f {
  return f(a);
}
