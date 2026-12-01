// expect: reject 3:23 runtime-sized arrays must be used with an address space
fn f() -> S { }
struct S { a: u32, b: array<u32> }
