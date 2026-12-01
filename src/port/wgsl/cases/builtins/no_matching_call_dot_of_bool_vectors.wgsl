// expect: reject 2:18 no matching call to 'dot(vec2<bool>, vec2<bool>)'
fn f() { let a = dot(vec2(true, false), vec2(true, true)); }
