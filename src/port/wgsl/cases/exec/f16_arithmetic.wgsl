// expect: accept
// tint: reject  the oracle device lacks shader-f16
// run add(0.1h, 0.2h) = 0.2998046875h
// run add(65504h, 65504h) = inf
// run sub(1h, 0.000244140625h) = 1h
// run mul(3h, 0.5h) = 1.5h
// run mul(300h, 300h) = inf
// run div(1h, 3h) = 0.333251953125h
// run div(-7h, 2h) = -3.5h
// run rem(5.5h, 2h) = 1.5h
// run rem(-5.5h, 2h) = -1.5h
// run neg(1.5h) = -1.5h
// run vadd((1h, 2h, 3h), (0.5h, 0.25h, 4h)) = (1h, 1.5h, 10h)
// run vscale((2h, 4h), 3h) = (7.5h, 12.75h)
// run compound(1.5h) = 1.125h
// run less(1h, 2h) = (true, true, false, false)
// run less(2h, 2h) = (false, true, false, true)
// run equal(0h, -0h) = (true, false)
// run equal(nan, nan) = (false, true)
// run matvec(((1h, 2h), (3h, 4h)), (1h, 0.5h)) = (2.5h, 4h)
// run vecmat((1h, 0.5h), ((1h, 2h), (3h, 4h))) = (2h, 5h)
// run matmat(((1h, 0h), (0h, 2h)), ((1h, 2h), (3h, 4h))) = ((1h, 4h), (3h, 8h))
// run sum(((1h, 2h), (3h, 4h)), ((0.5h, 0.5h), (1h, 1h))) = ((1.5h, 2.5h), (4h, 5h))
// run pick((1h, 2h), (3h, 4h), (true, false)) = (3h, 2h)
// run make(1.5h) = (1.5h, (1.5h, 3h)) ; g = (1.5h, 3h, 4.5h)
enable f16;
struct S { a: f16, b: vec2h }
var<private> g: vec3h;
fn add(a: f16, b: f16) -> f16 { return a + b; }
fn sub(a: f16, b: f16) -> f16 { return a - b; }
fn mul(a: f16, b: f16) -> f16 { return a * b; }
fn div(a: f16, b: f16) -> f16 { return a / b; }
fn rem(a: f16, b: f16) -> f16 { return a % b; }
fn neg(a: f16) -> f16 { return -a; }
fn vadd(a: vec3h, b: vec3h) -> vec3h { return a + b * 2h - 1; }
fn vscale(a: vec2h, s: f16) -> vec2h { return a * s + s / a; }
fn compound(a: f16) -> f16 {
	var x = a;
	x += 1h;
	x *= 2;
	x -= 0.5;
	x /= 4h;
	return x;
}
fn less(a: f16, b: f16) -> vec4<bool> { return vec4<bool>((a < b), (a <= b), (a > b), (a >= b)); }
fn equal(a: f16, b: f16) -> vec2<bool> { return vec2<bool>(a == b, a != b); }
fn matvec(m: mat2x2h, v: vec2h) -> vec2h { return m * v; }
fn vecmat(v: vec2h, m: mat2x2h) -> vec2h { return v * m; }
fn matmat(a: mat2x2h, b: mat2x2h) -> mat2x2h { return a * b; }
fn sum(a: mat2x2h, b: mat2x2h) -> mat2x2h { return a + b - b + b; }
fn pick(a: vec2h, b: vec2h, c: vec2<bool>) -> vec2h { return select(a, b, c); }
fn make(x: f16) -> S {
	g = vec3h(x, x * 2, x * 3);
	return S(x, vec2h(x, x * 2));
}
