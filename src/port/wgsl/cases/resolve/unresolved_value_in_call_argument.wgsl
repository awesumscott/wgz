// expect: reject 3:12 unresolved value 'y'
fn g(x: i32) {}
fn f() { g(y); }
