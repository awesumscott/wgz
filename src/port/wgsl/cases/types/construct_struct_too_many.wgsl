// expect: reject 3:11 structure constructor has too many inputs: expected 2, found 3
struct S { a: f32, b: i32 }
const a = S(1, 2, 3);
