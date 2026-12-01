// expect: reject 2:23 runtime-sized arrays cannot be used in the <function> address space
struct S { a: u32, b: array<u32> }
fn f() { var a: S; }
