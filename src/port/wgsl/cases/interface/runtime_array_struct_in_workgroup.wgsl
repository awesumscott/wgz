// expect: reject 3:1 variables in 'workgroup' address space must have a fixed footprint
struct S { a: f32, b: array<f32> }
var<workgroup> w: S;
