// expect: reject 3:23 integer division by zero is invalid
// naga: accept
fn f() { var x = 1; x /= 0; }
