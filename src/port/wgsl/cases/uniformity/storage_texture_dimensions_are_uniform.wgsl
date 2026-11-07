// expect: accept
@group(0) @binding(0) var t: texture_2d<f32>;
@group(0) @binding(1) var s: sampler;
@group(2) @binding(0) var st: texture_storage_2d<r32float, write>;
@fragment fn fs() -> @location(0) vec4f {
  if (textureDimensions(st).x > 4u) { return textureSample(t, s, vec2f(0.5)); }
  return vec4f(0);
}
