// expect: reject 3:49 no matching call to 'arrayLength(ptr<function, array<f32, 2>, read_write>)'
@group(0) @binding(0) var<storage, read_write> y: array<f32>;
fn f() -> u32 { var v = array<f32, 2>(); return arrayLength(&v); }
