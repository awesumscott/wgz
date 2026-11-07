// expect: accept
// run f(1u) = ; s = (1u, (0.0, -1.0, 0.0))
// run f(3u) = ; s = (1u, (0.0, -1.0, 0.0))
struct S { n: u32, v: vec3f }
var<private> s: S;
fn f(i: u32) {
	var a = array<i32, 4>();
	a[i] += 2;
	a[i + 1u] <<= 1u;
	s.n++;
	s.v *= 2.0;
	s.v.y -= 1.0;
	var k = 3i;
	k--;
	k |= 4;
}
