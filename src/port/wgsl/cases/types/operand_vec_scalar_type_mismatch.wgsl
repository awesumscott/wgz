// expect: reject 2:18 no matching overload for 'operator + (u32, vec3<f32>)'
fn f() { let a = 1u + vec3f(); }
