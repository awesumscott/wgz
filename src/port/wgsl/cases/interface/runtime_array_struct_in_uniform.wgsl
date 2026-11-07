// expect: reject 3:23 variables in 'uniform' address space must have a fixed footprint
struct S { a: f32, b: array<f32> }
@group(0) @binding(0) var<uniform> x: S;
