// expect: reject 3:24 integer division by zero is invalid
// naga: accept
fn f() { var x = 1u; x %= 0u; }
