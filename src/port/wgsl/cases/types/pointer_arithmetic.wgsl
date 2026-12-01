// expect: reject 2:41 no matching overload for 'operator + (ptr<function, i32, read_write>, abstract-int)'
fn f() { var v = 1; let b = &v; let c = b + 1; }
