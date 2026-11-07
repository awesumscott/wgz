// expect: reject 2:14 cannot use value of type 'abstract-int' as address space
fn f() { var<1 + 1> x: i32; }
