// expect: reject 2:18 no matching overload for 'operator + (vec3<f32>, vec2<f32>)'
fn f() { let a = vec3f() + vec2f(); }
