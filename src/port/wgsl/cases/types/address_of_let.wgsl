// expect: reject 2:30 cannot take the address of 'let v'
fn f() { let v = 1; let b = &v; }
