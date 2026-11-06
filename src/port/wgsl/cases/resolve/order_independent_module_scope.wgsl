// expect: accept
fn f() -> f32 { return g(K) + p.a + h; }
fn g(x: f32) -> f32 { return x; }
const K: f32 = 2.0;
var<private> h: f32;
var<private> p: S;
struct S { a: f32 }
