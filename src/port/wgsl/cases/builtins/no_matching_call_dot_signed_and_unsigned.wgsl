// expect: reject 2:18 no matching call to 'dot(vec2<i32>, vec2<u32>)'
fn f() { let a = dot(vec2i(1), vec2u(1)); }
