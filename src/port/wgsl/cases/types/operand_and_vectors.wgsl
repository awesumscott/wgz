// expect: reject 2:18 no matching overload for 'operator && (vec2<bool>, vec2<bool>)'
fn f() { let a = vec2<bool>() && vec2<bool>(); }
