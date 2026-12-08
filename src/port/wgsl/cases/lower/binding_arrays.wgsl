// expect: accept
// tint: reject  Tint has no binding_array of samplers
enable wgz_binding_arrays;
@group(0) @binding(0) var t: binding_array<texture_2d<f32>, 4>;
@group(0) @binding(4) var s: binding_array<sampler, 2>;
@group(1) @binding(1) var u: binding_array<texture_2d<u32>, 3>;
fn sample_at(tex: texture_2d<f32>, smp: sampler, uv: vec2f) -> vec4f { return textureSample(tex, smp, uv); }
@fragment fn fs(@location(0) @interpolate(flat) i: u32, @location(1) uv: vec2f) -> @location(0) vec4f {
	let dynamic = sample_at(t[i], s[i], uv);
	let fixed = textureSampleLevel(t[2], s[1], uv, 0.0);
	let size = textureDimensions(t[i]);
	let texel = textureLoad(u[i], vec2i(size) / 2, 0) + textureLoad(u[2], vec2i(0), 0);
	return dynamic + fixed + vec4f(texel);
}
