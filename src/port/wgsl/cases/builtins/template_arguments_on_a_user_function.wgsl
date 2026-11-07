// expect: reject 3:18 function 'g' does not take template arguments
fn g() -> f32 { return 1; }
fn f() { let y = g<f32>(); }
