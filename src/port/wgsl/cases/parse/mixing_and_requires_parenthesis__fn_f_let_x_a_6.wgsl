// expect: reject 2:20 mixing '==' and '==' requires parenthesis
fn f() { let x = a == b == c; }