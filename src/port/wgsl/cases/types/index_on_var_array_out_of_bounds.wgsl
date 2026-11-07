// expect: reject 2:34 index 3 out of bounds [0..2]
fn f() { var v: array<f32, 3>; v[3] = 1.0; }
