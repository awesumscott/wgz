// expect: reject 3:24 no matching call to 'arrayLength(array<f32>)'
@group(0) @binding(0) var<storage, read_write> y: array<f32>;
fn f() -> u32 { return arrayLength(y); }
