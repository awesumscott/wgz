// expect: accept
@group(0) @binding(0) var t: texture_2d<f32>;
@group(0) @binding(1) var s: sampler;
@group(1) @binding(2) var<storage, read> ro: array<f32>;
@fragment fn fs() -> @location(0) vec4f {
  if (ro[0] > 0.0) { return textureSample(t, s, vec2f(0.5)); }
  return vec4f(0);
}
