// expect: reject 3:10 too few arguments in call to 'g', expected 1, got 0
fn g(a: i32) { }
fn f() { g(); }
