// expect: reject 2:18 no matching overload for 'operator << (abstract-int, abstract-float)'
fn f() { let a = 1 << 1.0; }
