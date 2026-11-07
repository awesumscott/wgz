// expect: accept
@group(0) @binding(0) var t: texture_2d<f32>;
@group(0) @binding(1) var s: sampler;
@fragment fn fs(@location(0) a: f32) -> @location(0) vec4f {
  var arr = array<f32, 4>(1.0, 1.0, 1.0, 1.0);
  arr[2] = 1.0;
  if (arr[0] > 0.0) { return textureSample(t, s, vec2f(0.5)); }
  return vec4f(a);
}
