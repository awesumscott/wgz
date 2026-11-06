// expect: reject 2:29 cannot use access enumerant 'read' as value
fn f() { let x = array<f32, read>(); }
