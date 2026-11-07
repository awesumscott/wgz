// expect: reject 2:30 no matching overload for 'operator << (u32, i32)'
fn f() { var s = 1i; let a = 1u << s; }
