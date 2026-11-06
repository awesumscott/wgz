// expect: reject 2:22 unable to parse right side of + expression
fn f() { let x = 1 + ; let y = 1e; }