// expect: reject 2:20 mixing '<' and '<' requires parenthesis
fn f() { let x = 1 < 2 < 3; }