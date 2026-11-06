// expect: accept
struct S { a: f32 }
fn g() {}
fn f() { let S = 1; let g = S; }
