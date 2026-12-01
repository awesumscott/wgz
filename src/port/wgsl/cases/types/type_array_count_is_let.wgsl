// expect: reject 2:39 array count must evaluate to a constant integer expression or override variable
fn f() { let n = 3; var a: array<f32, n>; }
