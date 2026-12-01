// expect: reject 2:18 no matching call to 'max(abstract-float, u32)'
fn f() { let a = max(1.0, 1u); }
