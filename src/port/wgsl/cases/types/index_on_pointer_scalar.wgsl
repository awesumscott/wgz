// expect: reject 2:41 cannot index type 'i32'
fn f() { var v = 1; let b = &v; let c = b[0]; }
