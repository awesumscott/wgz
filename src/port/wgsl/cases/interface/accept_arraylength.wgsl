// expect: accept
struct S { a: f32, b: array<f32> }
@group(0) @binding(0) var<storage, read_write> y: S;
@group(0) @binding(1) var<storage> z: array<vec4f>;
fn f() -> u32 { return arrayLength(&y.b) + arrayLength(&z); }
fn g(i: u32) -> f32 { return y.b[min(i, arrayLength(&y.b) - 1u)]; }
