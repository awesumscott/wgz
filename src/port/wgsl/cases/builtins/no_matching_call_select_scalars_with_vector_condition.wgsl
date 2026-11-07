// expect: reject 2:18 no matching call to 'select(abstract-int, abstract-int, vec2<bool>)'
fn f() { let a = select(1, 2, vec2(true, false)); }
