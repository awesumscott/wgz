// expect: reject 2:44 no matching overload for 'operator + (u32, f32)'
fn f() { let a = 1u; let b = 1.0f; let c = a + b; }
