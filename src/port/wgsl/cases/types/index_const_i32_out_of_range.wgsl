// expect: reject 2:42 value 3000000000 cannot be represented as 'i32'
fn f() { var v: array<f32, 3>; let b = v[3000000000]; }
