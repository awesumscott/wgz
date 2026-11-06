// expect: reject 3:18 unresolved value 'x'
fn f() { let x = 1; }
fn g() { let y = x; }
