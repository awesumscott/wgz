// expect: reject 2:10 only variables in <storage> address space may specify an access mode
fn f() { var<function, read_write> x: f32; }
