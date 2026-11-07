// expect: accept
@group(0) @binding(0) var t: texture_2d<f32>;
@group(0) @binding(1) var s: sampler;
@fragment fn fs(@location(0) a: f32) -> @location(0) vec4f {
  var n = 0;
  for (var i = 0; i < 4; i++) { if (a > f32(i)) { break; } n++; }
  return textureSample(t, s, vec2f(f32(n)));
}
