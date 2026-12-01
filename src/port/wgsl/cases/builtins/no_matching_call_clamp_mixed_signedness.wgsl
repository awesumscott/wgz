// expect: reject 2:18 no matching call to 'clamp(i32, u32, abstract-int)'
fn f() { let a = clamp(1i, 2u, 3); }
