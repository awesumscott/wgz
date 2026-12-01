// expect: reject 3:18 no matching overload for 'operator + (i32, u32)'
fn g(a: i32) -> i32 { return a; }
fn f() { let x = g(1) + 1u; }
