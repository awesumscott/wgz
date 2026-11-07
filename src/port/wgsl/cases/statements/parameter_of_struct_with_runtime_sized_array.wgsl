// expect: reject 2:23 runtime-sized arrays must be used with an address space
struct S { a: u32, b: array<u32> }
fn f(a: S) { }
