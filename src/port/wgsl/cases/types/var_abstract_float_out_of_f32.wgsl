// expect: reject 2:18 value 1.0000000000000001e+50 cannot be represented as 'f32'
fn f() { var a = 1.0e50; }
