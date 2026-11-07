// expect: reject 2:18 no matching call to 'select(abstract-float, u32, bool)'
fn f() { let a = select(1.0, 1u, true); }
