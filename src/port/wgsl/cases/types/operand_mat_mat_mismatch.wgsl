// expect: reject 2:18 no matching overload for 'operator * (mat2x3<f32>, mat2x3<f32>)'
fn f() { let a = mat2x3f() * mat2x3f(); }
