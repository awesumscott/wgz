// expect: reject 3:28 array count must evaluate to a constant integer expression or override variable
fn g() -> u32 { return 1; }
fn f() { var a: array<f32, g()>; }
