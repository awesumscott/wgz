// expect: reject 3:30 integer division by zero is invalid
// naga: accept
fn f() { var x = 1u; let a = x / 0u; }
