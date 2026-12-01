// expect: accept
// run vs(((1.0, 2.0, 3.0), (0.5, 0.25), 9u), (10.0, 20.0, 30.0, 40.0)) = ((11.0, 22.0, 33.0, 41.0), (0.5, 0.25), 9u, 1.0)
struct VsIn { @location(0) pos: vec3f, @location(1) uv: vec2f, @builtin(vertex_index) vi: u32 }
struct VsOut { @builtin(position) clip: vec4f, @location(0) uv: vec2f, @location(1) @interpolate(flat) id: u32, @location(2) @interpolate(linear, centroid) w: f32 }
@vertex fn vs(in: VsIn, @location(2) extra: vec4f) -> VsOut {
	var o: VsOut;
	o.clip = vec4f(in.pos, 1.0) + extra;
	o.uv = in.uv;
	o.id = in.vi;
	o.w = 1.0;
	return o;
}
struct FsOut { @location(0) color: vec4f, @builtin(frag_depth) depth: f32 }
@fragment fn fs(v: VsOut, @builtin(front_facing) front: bool) -> FsOut {
	var o: FsOut;
	o.color = vec4f(v.uv, f32(v.id), v.w);
	if (front) { o.depth = 0.5; }
	return o;
}
