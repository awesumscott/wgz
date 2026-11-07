// expect: accept
@group(0) @binding(0) var t: texture_2d<f32>;
@group(0) @binding(1) var s: sampler;
@fragment fn fs(@location(0) a: f32) -> @location(0) vec4f {
  if (a > 0.0) { return vec4f(textureLoad(t, vec2i(0), 0)) + vec4f(vec2f(textureDimensions(t)), 0, 0); }
  return vec4f(0);
}
