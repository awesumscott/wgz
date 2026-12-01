// expect: reject 9:10 'textureSample' must only be called from uniform control flow
// naga: accept  naga has no uniformity analysis
@group(0) @binding(0) var t: texture_2d<f32>;
@group(0) @binding(1) var s: sampler;
@fragment fn fs(@location(0) a: f32) -> @location(0) vec4f {
  for (var i = 0; i < 4; i++) {
    if (a > f32(i)) { return vec4f(1); }
  }
  return textureSample(t, s, vec2f(0.5));
}
