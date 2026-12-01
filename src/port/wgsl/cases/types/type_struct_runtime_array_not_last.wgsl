// expect: reject 2:12 runtime arrays may only appear as the last member of a struct
struct S { a: array<f32>, b: f32 }
