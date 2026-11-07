// expect: reject 2:27 cannot assign to value of type 'f32'
fn f() { let a = vec2f(); a.x = 1.0; }
