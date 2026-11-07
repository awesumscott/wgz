// expect: reject 2:18 no matching call to 'select(abstract-int, abstract-int, abstract-int)'
fn f() { let a = select(1, 2, 1); }
