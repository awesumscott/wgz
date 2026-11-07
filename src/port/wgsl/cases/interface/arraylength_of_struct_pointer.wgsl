// expect: reject 4:24 no matching call to 'arrayLength(ptr<storage, S, read_write>)'
struct S { a: f32, b: array<f32> }
@group(0) @binding(0) var<storage, read_write> y: S;
fn f() -> u32 { return arrayLength(&y); }
