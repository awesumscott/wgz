// expect: reject 3:10 ignoring return value of builtin 'arrayLength'
@group(0) @binding(0) var<storage> h: array<u32>;
fn f() { arrayLength(&h); }
