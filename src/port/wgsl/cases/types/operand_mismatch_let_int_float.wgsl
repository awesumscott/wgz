// expect: reject 2:29 no matching overload for 'operator + (i32, abstract-float)'
fn f() { let a = 1; let b = a + 1.0; }
