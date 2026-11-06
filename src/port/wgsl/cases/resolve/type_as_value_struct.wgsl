// expect: reject 3:18 cannot use type 'S' as value
struct S { a: f32 }
fn f() { let x = S; }
