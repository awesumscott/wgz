// expect: accept
// tint: reject  the oracle device lacks shader-f16
// run unary_exact((-1.25h, 2.5h, 3.5h, -0.5h)) = (1.25h, 0.75h, 2h, -1h)
// run sqrt_h(2h) = 1.4140625h ~ 0.001
// run inverse_sqrt_h(2h) = 0.70703125h ~ 0.001
// run exp_h(1.5h) = 4.48046875h ~ 0.001
// run log_h(3h) = 1.0986328125h ~ 0.001
// run trig((1h, 1h, 1h)) = (0.84130859375h, 0.54052734375h, 1.54296875h) ~ 0.001
// run pow_h(1.5h, 2.5h) = 2.755859375h ~ 0.001
// run atan2_h(1h, 2h) = 0.463623046875h ~ 0.001
// run limits(5h, -1h, 0.5h) = (1h, -1h, 0.5h, 5h)
// run steps(0.25h) = (0h, 1h, 0.15625h, 1.5h)
// run vectors((3h, 4h, 0h), (0h, 0h, 1h)) = (5h, 0.60009765625h, 0.7998046875h, 0h) ~ 0.001
// run crossed((1h, 0h, 0h), (0h, 1h, 0h)) = (0h, 0h, 1h)
// run reflected((1h, -1h), (0h, 1h)) = (1h, 1h)
// run dotted((1h, 2h, 3h), (4h, 5h, 6h)) = 32h
enable f16;
fn unary_exact(v: vec4h) -> vec4h { return vec4h(abs(v.x), fract(v.x), round(v.y), floor(v.w)); }
fn sqrt_h(x: f16) -> f16 { return sqrt(x); }
fn inverse_sqrt_h(x: f16) -> f16 { return inverseSqrt(x); }
fn exp_h(x: f16) -> f16 { return exp(x); }
fn log_h(x: f16) -> f16 { return log(x); }
fn trig(v: vec3h) -> vec3h { return vec3h(sin(v.x), cos(v.y), cosh(v.z)); }
fn pow_h(x: f16, y: f16) -> f16 { return pow(x, y); }
fn atan2_h(y: f16, x: f16) -> f16 { return atan2(y, x); }
fn limits(a: f16, b: f16, c: f16) -> vec4h { return vec4h(clamp(a, 0h, 1h), min(a, b), clamp(c, b, a), max(max(a, b), c)); }
fn steps(t: f16) -> vec4h { return vec4h(step(0.5h, t), step(t, 0.5h), smoothstep(0h, 1h, t), mix(1h, 3h, t)); }
fn vectors(a: vec3h, b: vec3h) -> vec4h {
	let n = normalize(a);
	return vec4h(length(a), n.x, n.y, length(b) - 1);
}
fn crossed(a: vec3h, b: vec3h) -> vec3h { return cross(a, b); }
fn reflected(i: vec2h, n: vec2h) -> vec2h { return reflect(i, n); }
fn dotted(a: vec3h, b: vec3h) -> f16 { return dot(a, b); }
