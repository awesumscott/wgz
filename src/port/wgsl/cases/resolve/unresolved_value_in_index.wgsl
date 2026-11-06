// expect: reject 2:42 unresolved value 'i'
fn f() { var a: array<f32, 2>; let x = a[i]; }
