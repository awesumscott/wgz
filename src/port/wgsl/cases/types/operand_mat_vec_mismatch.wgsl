// expect: reject 2:54 no matching overload for 'operator * (mat2x2<f32>, vec3<f32>)'
fn f() { let a = mat2x2f(); let b = vec3f(); let c = a * b; }
