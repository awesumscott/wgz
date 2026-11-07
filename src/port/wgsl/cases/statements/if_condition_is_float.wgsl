// expect: reject 2:52 if statement condition must be bool, got f32
fn f() { var b = true; var x = 1.0; if (b) { } if (x) { } }
