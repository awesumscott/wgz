// expect: reject 3:11 struct member c not found
struct S { a: f32, b: i32 }
const a = S(1, 2).c;
