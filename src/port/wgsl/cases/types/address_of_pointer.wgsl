// expect: reject 2:31 cannot take the address of value of type 'ptr<function, i32, read_write>'
fn f() { var v = 1; let b = &(&v); }
