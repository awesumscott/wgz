// expect: accept
@group(0) @binding(0) var t: texture_2d<f32>;
@group(0) @binding(1) var s: sampler;
@fragment fn fs() -> @location(0) vec4f {
  var c = vec4f(0);
  for (var i = 0; i < 4; i++) {
    for (var j = 0; j < 4; j++) {
      if (i == j) { continue; }
      c += textureSample(t, s, vec2f(0.5));
    }
  }
  return c;
}
