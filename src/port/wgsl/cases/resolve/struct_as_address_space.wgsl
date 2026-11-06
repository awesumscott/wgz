// expect: reject 3:5 cannot use type 'S' as address space
struct S { a: f32 }
var<S> x: i32;
