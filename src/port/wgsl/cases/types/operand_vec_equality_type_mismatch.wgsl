// expect: reject 2:18 no matching overload for 'operator == (vec3<f32>, vec3<u32>)'
fn f() { let a = vec3f() == vec3u(); }
