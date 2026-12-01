// expect: reject 3:22 function 'g' does not return a value
fn g() { }
fn f() { var x = max(g(), 1); }
