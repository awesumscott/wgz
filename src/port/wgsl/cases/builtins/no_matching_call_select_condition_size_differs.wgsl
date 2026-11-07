// expect: reject 2:18 no matching call to 'select(vec3<f32>, vec3<f32>, vec2<bool>)'
fn f() { let a = select(vec3f(1), vec3f(2), vec2(true, false)); }
