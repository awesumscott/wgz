// expect: reject 2:37 cannot assign 'array<f32, 3>' to 'array<f32, 2>'
fn f() { var a = array<f32, 2>(); a = array<f32, 3>(); }
