// expect: reject 2:25 no matching overload for 'operator <<= (f32, u32)'
fn f() { var x = 1.0; x <<= 1u; }
