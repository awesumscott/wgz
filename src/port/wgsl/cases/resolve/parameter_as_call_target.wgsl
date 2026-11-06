// expect: reject 2:24 cannot use parameter 'p' as call target
fn f(p: i32) { let x = p(1); }
