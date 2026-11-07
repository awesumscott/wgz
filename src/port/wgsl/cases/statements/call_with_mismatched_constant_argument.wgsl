// expect: reject 3:12 type mismatch for argument 1 in call to 'g', expected 'i32', got 'u32'
fn g(a: i32) { }
fn f() { g(1u); }
