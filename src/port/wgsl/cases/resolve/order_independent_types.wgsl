// expect: accept
struct A { b: B, c: array<C, N> }
struct B { x: f32 }
struct C { y: f32 }
const N = 4;
fn f(a: A) -> B { return a.b; }
