// expect: reject 2:18 no matching call to 'cross(vec2<abstract-float>, vec2<abstract-float>)'
fn f() { let a = cross(vec2(1.0, 2.0), vec2(1.0, 2.0)); }
