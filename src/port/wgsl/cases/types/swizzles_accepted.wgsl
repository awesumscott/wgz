// expect: accept
const a = vec3f(1, 2, 3).zyx;
const b = vec3f(1, 2, 3).zz;
const c = vec3f(1, 2, 3).xxxx;
const d = vec3f(1, 2, 3).rgb;
const e = vec4f(1, 2, 3, 4).abgr;
const f = vec4f(1, 2, 3, 4).w;
const g = vec4f(1, 2, 3, 4).xy;
fn h() {
	var v = vec4f();
	let a = v.xyz;
	let b = v.w;
	let c = (v + v).zw;
	v.z = 1.0;
}
