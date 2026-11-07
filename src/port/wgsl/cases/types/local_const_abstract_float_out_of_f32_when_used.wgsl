// expect: reject 2:36 value 1.0000000000000001e+50 cannot be represented as 'f32'
fn f() { const a = 1.0e50; let b = a; }
