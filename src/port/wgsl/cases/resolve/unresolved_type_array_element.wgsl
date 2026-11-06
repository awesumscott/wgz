// expect: reject 2:24 unresolved type 'foo'
fn f() { let x = array<foo, 2>(1, 2); }
