// expect: accept
// Lines the GPU harness leaves to the interpreter: a value that cannot be stored in a buffer, a bound variable.
// run any2((true, false)) = true
// run any2((false, false)) = false
// run scaled(2.0) = 0.0
@group(0) @binding(0) var<uniform> u: f32;
fn any2(a: array<bool, 2>) -> bool { return a[0] | a[1]; }
fn scaled(x: f32) -> f32 { return x * u; }
