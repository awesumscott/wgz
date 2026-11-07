// expect: reject 2:23 cannot modify value of type 'abstract-int'
fn f() { const y = 1; y--; }
