// expect: reject 3:28 struct member b not found
struct S { a: f32 }
fn f() { var s: S; let b = s.b; }
