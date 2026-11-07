// expect: reject 9:25 'textureSample' must only be called from uniform control flow
// naga: accept  naga has no uniformity analysis
@group(0) @binding(0) var t: texture_2d<f32>;
@group(0) @binding(1) var s: sampler;
@group(1) @binding(0) var<uniform> u: vec4f;
@fragment fn fs(@location(0) a: f32) -> @location(0) vec4f {
  var x = 1.0;
  if (u.x > 0.0) { x = a; }
  if (x > 0.0) { return textureSample(t, s, vec2f(0.5)); }
  return vec4f(0);
}
