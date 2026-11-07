// expect: accept
fn f() { let a = 1; let b = a + 1; var arr: array<f32, 4>; arr[a] = 1.0; }
