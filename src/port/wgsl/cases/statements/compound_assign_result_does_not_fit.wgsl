// expect: reject 2:25 cannot assign 'vec3<f32>' to 'f32'
fn f() { var x = 1.0; x *= vec3f(); }
