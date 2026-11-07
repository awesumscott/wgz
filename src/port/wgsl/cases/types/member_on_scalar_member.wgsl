// expect: reject 3:28 cannot index into expression of type 'f32'
struct S { a: f32 }
fn f() { var s: S; let b = s.a.x; }
