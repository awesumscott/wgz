// expect: accept
struct VO {
	@builtin(position) p: vec4f,
	@location(0) @interpolate(flat) a: u32,
	@location(1) @interpolate(flat) b: vec3<i32>,
	@location(2) @interpolate(linear) c: f32,
	@location(3) @interpolate(linear, centroid) d: vec2f,
	@location(4) @interpolate(perspective, sample) e: vec4f,
	@location(5) @interpolate(flat, first) f: u32,
	@location(6) @interpolate(flat, either) g: i32,
	@location(7) h: f32,
}
@vertex fn vs() -> VO { return VO(); }
@fragment fn fs(v: VO) -> @location(0) vec4f { return v.p; }
