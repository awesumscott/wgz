// expect: reject 2:28 expected '{' for case statement
fn f() { switch 1 { default, 1 {} } }