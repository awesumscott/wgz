// expect: reject 7:13 'textureSample' must only be called from uniform control flow
// naga: accept  naga has no uniformity analysis
@group(0) @binding(0) var t: texture_2d<f32>;
@group(0) @binding(1) var s: sampler;
@fragment fn fs(@location(0) a: f32) -> @location(0) vec4f {
  for (var i = 0; i < 4; i++) {
    let q = textureSample(t, s, vec2f(0.5));
    if (a > f32(i)) { break; }
  }
  return vec4f(0);
}
