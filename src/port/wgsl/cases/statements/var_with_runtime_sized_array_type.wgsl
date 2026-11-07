// expect: reject 2:17 runtime-sized arrays cannot be used in the <function> address space
fn f() { var a: array<f32>; }
