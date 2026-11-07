// expect: reject 3:18 no matching overload for 'operator < (vec2<bool>, vec2<bool>)'
// naga: accept
fn f() { let a = vec2<bool>() < vec2<bool>(); }
