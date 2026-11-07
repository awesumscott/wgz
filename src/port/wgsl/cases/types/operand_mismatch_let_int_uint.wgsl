// expect: reject 2:29 no matching overload for 'operator + (i32, u32)'
fn f() { let a = 1; let b = a + 1u; }
