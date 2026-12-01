// expect: reject 3:18 cannot convert value of type 'abstract-float' to type 'i32'
struct S { a: f32, b: i32 }
const a = S(1.0, 2.0);
