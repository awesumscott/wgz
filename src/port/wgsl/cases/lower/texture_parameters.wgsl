// expect: accept
@group(0) @binding(0) var t: texture_2d<f32>;
@group(0) @binding(1) var s: sampler;
fn sample_at(tex: texture_2d<f32>, smp: sampler, uv: vec2f) -> vec4f { return textureSampleLevel(tex, smp, uv, 0.0); }
fn size_of(tex: texture_2d<f32>) -> vec2u { return textureDimensions(tex); }
@fragment fn fs(@location(0) uv: vec2f) -> @location(0) vec4f {
	return sample_at(t, s, uv) + vec4f(vec2f(size_of(t)), 0.0, 0.0);
}
