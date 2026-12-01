// expect: accept
fn f(v: vec3f, s: f32, m: mat3x3f, u: vec3u, c: bool) -> vec3f {
	let a = v * s + s * v - s / v;
	let b = m * v + v * m;
	let d = (m * m) * s;
	let e = vec3f(u) + vec3f(1.0, 2.0, 3.0);
	let sh = (u >> vec3u(1u)) << vec3u(2u);
	let cmp = select(v, a, c);
	let cv = select(v, b, vec3<bool>(true, false, c));
	return mix(a, b, 0.25) + mix(d[0], e, s) + cmp + cv + vec3f(sh) + clamp(v, vec3f(0.0), vec3f(1.0));
}
