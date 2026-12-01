// expect: reject 2:23 runtime-sized arrays cannot be used in the <private> address space
struct S { a: f32, b: array<f32> }
var<private> x: S;
