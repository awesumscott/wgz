// expect: reject 2:25 expected ';' for initializer in for loop
fn f() { for (var i = 0 i < 4; ) {} }