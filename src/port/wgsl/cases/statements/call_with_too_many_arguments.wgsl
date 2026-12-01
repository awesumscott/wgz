// expect: reject 3:10 too many arguments in call to 'g', expected 1, got 2
fn g(a: f32) -> f32 { return a; }
fn f() { g(1, 2); }
