// expect: reject 2:1 cyclic dependency found: 'f' -> 'g' -> 'h' -> 'f'
fn f() { g(); }
fn g() { h(); }
fn h() { f(); }
