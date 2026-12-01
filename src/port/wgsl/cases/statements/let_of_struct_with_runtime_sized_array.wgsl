// expect: reject 3:23 runtime-sized arrays must be used with an address space
@group(0) @binding(0) var<storage> s: S;
struct S { a: u32, b: array<u32> }
fn f() { let a = s; }
