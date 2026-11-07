// expect: accept
@group(0) @binding(0) var t: texture_2d<f32>;
@group(0) @binding(1) var s: sampler;
@fragment fn fs(@location(0) a: f32) -> @location(0) vec4f {
  var v = 1.0;
  for (var i = 0; i < 4; i++) {
    let y = textureSample(t, s, vec2f(0.5));
    if (v > 0.0) { }
    v = a;
  }
  return vec4f(0);
}
