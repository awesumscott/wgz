// expect: reject 2:24 variable 'x' does not take template arguments
fn f(x: f32) { let y = x<f32>; }
