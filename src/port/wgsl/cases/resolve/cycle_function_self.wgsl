// expect: reject 2:1 cyclic dependency found: 'f' -> 'f'
fn f() { f(); }
