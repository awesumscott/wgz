// expect: reject 2:18 no matching overload for 'operator + (u32, abstract-float)'
fn f() { let a = 1u + 1.0; }
