// expect: accept
// run fs(0.25) = (0.0, 7.0, 0.0, 0.0) ; o = (0u, 0u)
// run fs(0.75) = (0.0, 7.0, 0.0, 0.0) ; o = (7u, 0u)
@group(0) @binding(0) var<storage, read_write> o: array<u32, 2>;
fn side() -> u32 { return 7u; }
@fragment fn fs(@location(0) x: f32) -> @location(0) vec4f {
	var n = 0u;
	if (x < 0.5) { discard; }
	n = side();
	o[0] = n;
	return vec4f(fwidth(x), f32(n), 0.0, 0.0);
}
