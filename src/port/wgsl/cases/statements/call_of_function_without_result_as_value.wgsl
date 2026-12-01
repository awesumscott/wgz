// expect: reject 3:18 function 'g' does not return a value
fn g() { }
fn f() { let x = g(); }
