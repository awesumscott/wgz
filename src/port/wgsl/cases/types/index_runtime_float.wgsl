// expect: reject 2:55 index must be of type 'i32' or 'u32', found: 'f32'
fn f() { var v: array<f32, 3>; var i = 1.0; let b = v[i]; }
