// expect: accept
struct S { a: array<u32, 4>, b: vec3f }
fn first(a: array<f32, 4>) -> f32 { return a[1]; }
fn make() -> S { var s: S; s.a[1]++; s.b.y = 1.0; return s; }
fn bump(i: u32) -> u32 { var s = make(); s.a[i]++; s.a[i] += 2u; return s.a[0]; }
fn mixed(x: u32, y: f32, z: vec2f) -> f32 { return y; }
fn g() -> f32 {
  var x = array<f32, 4>();
  x[2] = 1.0;
  var v = vec2f();
  let i = 3;
  mixed(1, v.x, v);
  mixed(u32(i), 2, vec2(1, 2));
  return first(x) + first(array<f32, 4>());
}
