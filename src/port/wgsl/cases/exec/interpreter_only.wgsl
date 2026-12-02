// expect: accept
// Lines the GPU harness leaves to the interpreter: a value that cannot be stored in a buffer, bound variables.
// run any2((true, false)) = true
// run any2((false, false)) = false
// run scaled(2.0) = 0.0
// run count() = 0u
@group(0) @binding(0) var<uniform> u: f32;
@group(0) @binding(1) var<storage, read> rt: array<u32>;
fn any2(a: array<bool, 2>) -> bool { return a[0] | a[1]; }
fn scaled(x: f32) -> f32 { return x * u; }
fn count() -> u32 { return arrayLength(&rt); }
