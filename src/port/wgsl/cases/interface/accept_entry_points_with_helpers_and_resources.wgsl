// expect: accept
struct Camera { view: mat4x4f, proj: mat4x4f, eye: vec3f }
struct VertexIn { @location(0) pos: vec3f, @location(1) uv: vec2f, @builtin(instance_index) instance: u32 }
struct VertexOut { @builtin(position) clip: vec4f, @location(0) uv: vec2f, @location(1) @interpolate(flat) id: u32 }
@group(0) @binding(0) var<uniform> cam: Camera;
@group(0) @binding(1) var tex: texture_2d<f32>;
@group(0) @binding(2) var smp: sampler;
@group(1) @binding(0) var<storage> models: array<mat4x4f>;
@group(1) @binding(1) var<storage, read_write> counters: array<Counter>;
struct Counter { n: u32 }
fn world(i: u32) -> mat4x4f { return models[i]; }
@vertex fn vs(v: VertexIn) -> VertexOut {
	var o: VertexOut;
	o.clip = cam.proj * cam.view * world(v.instance) * vec4f(v.pos, 1.0);
	o.uv = v.uv;
	o.id = v.instance;
	return o;
}
@fragment fn fs(i: VertexOut) -> @location(0) vec4f { return textureSample(tex, smp, i.uv); }
@compute @workgroup_size(8, 8) fn cs(@builtin(global_invocation_id) id: vec3u) { counters[0].n = id.x; }
