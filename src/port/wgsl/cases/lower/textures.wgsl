// expect: accept
@group(0) @binding(0) var t: texture_2d<f32>;
@group(0) @binding(1) var ti: texture_2d<u32>;
@group(0) @binding(2) var s: sampler;
@group(0) @binding(3) var w: texture_storage_2d<rgba8unorm, write>;
@group(0) @binding(4) var r: texture_storage_2d<r32uint, read_write>;
@fragment fn fs(@location(0) uv: vec2f) -> @location(0) vec4f {
	let a = textureSample(t, s, uv);
	let b = textureSample(t, s, uv, vec2(1, -1));
	let c = textureSampleLevel(t, s, uv, 2.0, vec2i(0, 1));
	let d = textureLoad(t, vec2i(1, 2), 0);
	let e = textureLoad(ti, vec2u(1u, 2u), 1);
	let f = textureLoad(r, vec2i(3, 4));
	let dim = textureDimensions(t) + textureDimensions(t, 1) + textureDimensions(w);
	textureStore(w, vec2i(dim), a + b + c + d);
	textureStore(r, vec2u(1u), vec4u(e.x + f.x));
	return a;
}
