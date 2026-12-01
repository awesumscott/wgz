// expect: reject 8:25 'textureSample' must only be called from uniform control flow
// naga: accept  naga has no uniformity analysis
@group(0) @binding(0) var t: texture_2d<f32>;
@group(0) @binding(1) var s: sampler;
@fragment fn fs(@builtin(position) p: vec4f) -> @location(0) vec4f {
  let x = p.x * 2.0;
  var y = x;
  if (y > 1.0) { return textureSample(t, s, vec2f(0.5)); }
  return vec4f(0);
}
