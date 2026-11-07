// expect: reject 3:22 user-declared functions cannot be called at module-scope
fn g() -> u32 { return 1; }
fn f() -> array<f32, g()> { }
