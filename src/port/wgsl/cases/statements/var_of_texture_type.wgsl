// expect: reject 2:17 function-scope 'var' must have a constructible type
fn f() { var t: texture_2d<f32>; }
