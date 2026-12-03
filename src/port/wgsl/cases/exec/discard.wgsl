// expect: accept
// discard demotes the invocation: it goes on and computes its result, but its later stores have no effect. In a loop and in a
// helper function. The GPU harness leaves entry points to the interpreter; spirv-val checks the module.
// run fs(0.25) = (3.0, 0.5, 0.0, 1.0) ; o = (1u, 0u, 0u)
// run fs(0.75) = (3.0, 1.5, 0.0, 1.0) ; o = (1u, 2u, 0u)
// run fs(2.0) = (3.0, 4.0, 0.0, 1.0) ; o = (1u, 2u, 3u)
@group(0) @binding(0) var<storage, read_write> o: array<u32, 3>;
fn reject(x: f32) -> f32 {
	if (x < 0.5) { discard; }
	return x * 2.0;
}
@fragment fn fs(@location(0) x: f32) -> @location(0) vec4f {
	var hits = 0u;
	for (var i = 0u; i < 3u; i++) {
		if (f32(i) * 0.5 > x) { discard; }
		o[i] = i + 1u;
		hits += 1u;
	}
	return vec4f(f32(hits), reject(x), 0.0, 1.0);
}
