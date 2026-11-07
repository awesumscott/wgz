// expect: accept
// run f() = (4.0, 4.0, 4.0, 6.0)
fn f() -> vec4f {
	var clip = vec4f(1.0, 2.0, 3.0, 4.0);
	clip.z = clip.w * 0.5;
	clip.x += 1.0;
	let b = clip.zyx;
	let c = clip.wz;
	return vec4f(b, c.x) + clip.xxyy;
}
