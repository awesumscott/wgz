// expect: reject 3:20 user-declared functions cannot be called at module-scope
fn g() -> u32 { return 1; }
fn f(a: array<f32, g()>) { }
