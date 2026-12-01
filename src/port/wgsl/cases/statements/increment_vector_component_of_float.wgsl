// expect: reject 2:28 increment statement can only be applied to an integer scalar
fn f() { var x = vec2f(1); x[1]++; }
