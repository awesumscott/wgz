// expect: reject 2:23 no matching overload for 'operator += (i32, abstract-float)'
fn f() { var x = 1; x += 1.5; }
