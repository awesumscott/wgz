// expect: reject 3:31 type in structure constructor does not match struct member type: expected 'i32', found 'u32'
struct S { a: f32, b: i32 }
fn f(x: u32) { let a = S(1.0, x); }
