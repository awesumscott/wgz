// expect: reject 2:26 no matching call to 'max(vec2<u32>, abstract-float)'
fn f(x: vec2u) { let a = max(x, 1.5); }
