// expect: reject 3:10 function-scope 'var' must have a constructible type
@group(0) @binding(0) var t: texture_2d<f32>;
fn f() { var b = t; }
