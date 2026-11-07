// expect: reject 3:11 structure constructor has too few inputs: expected 2, found 1
struct S { a: f32, b: i32 }
const a = S(1.0);
