// expect: reject 2:45 index 3 out of bounds [0..2]
fn f() { let v = array<f32, 3>(); let b = v[3]; }
