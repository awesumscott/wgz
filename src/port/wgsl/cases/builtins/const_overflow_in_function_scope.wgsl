// expect: reject 2:20 e^100.0 cannot be represented as 'f32'
fn f() { const a = exp(100.0f); }
