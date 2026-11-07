// expect: reject 2:18 no matching overload for 'operator < (vec2<f32>, vec3<f32>)'
fn f() { let a = vec2f() < vec3f(); }
