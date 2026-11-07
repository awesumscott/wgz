// expect: reject 3:14 runtime-sized arrays must be used with an address space
@group(0) @binding(0) var<storage> s: array<u32>;
fn f() { let a = s; }
