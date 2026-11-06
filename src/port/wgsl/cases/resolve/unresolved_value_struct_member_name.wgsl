// expect: reject 3:18 unresolved value 'a'
struct S { a: f32 }
fn f() { let x = a; }
