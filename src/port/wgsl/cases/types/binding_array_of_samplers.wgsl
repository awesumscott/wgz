// expect: accept
// tint: reject  Tint has no binding_array of samplers
enable wgz_binding_arrays;
@group(0) @binding(0) var t: binding_array<texture_2d<f32>, 4>;
@group(0) @binding(4) var s: binding_array<sampler, 2>;
@fragment fn fs(@location(0) @interpolate(flat) i: u32, @location(1) uv: vec2f) -> @location(0) vec4f {
  return textureSample(t[i], s[i & 1u], uv) + textureSampleLevel(t[3], s[1], uv, 0.0);
}
