// expect: reject 2:20 redeclaration of 'a'
fn f(a: i32) { let a = 1; }
