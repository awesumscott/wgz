// expect: reject 2:18 no matching call to 'max(vec2<f32>, abstract-float)'
fn f() { let a = max(vec2f(1), 1.0); }
