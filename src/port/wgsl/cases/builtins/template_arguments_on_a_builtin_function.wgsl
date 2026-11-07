// expect: reject 2:18 no matching call to 'max<f32>(abstract-int, abstract-int)'
fn f() { let y = max<f32>(1, 2); }
