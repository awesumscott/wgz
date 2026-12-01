// expect: reject 2:31 cannot take the address of value of type 'i32'
fn f() { var v = 1; let b = &(v + 1); }
