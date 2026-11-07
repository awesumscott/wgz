// expect: reject 3:24 type mismatch for argument 1 in call to 'g', expected 'f32', got 'u32'
fn g(a: f32) -> f32 { return a; }
fn f() { var x = 1u; g(x); }
