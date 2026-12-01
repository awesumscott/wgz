// expect: accept
struct S { a: f32 }
fn scale(v: vec2f, k: f32) -> vec2f { return v * k; }
fn make() -> S { var s: S; s.a = 1.0; return s; }
fn noop() { }
fn first(s: S) -> f32 { return s.a; }
fn caller(x: u32) -> f32 {
  noop();
  scale(vec2f(), 1);
  let v = scale(vec2(1, 2), 2) + scale(vec2f(1.0), 0.5);
  let t = first(make()) + max(first(make()), 1.0);
  let u = f32(callee_after(x));
  var arr: array<f32, 2>;
  arr[callee_after(1)] = scale(vec2f(), 1.0).x;
  return v.x + t + u;
}
fn callee_after(x: u32) -> u32 { return x + 1u; }
