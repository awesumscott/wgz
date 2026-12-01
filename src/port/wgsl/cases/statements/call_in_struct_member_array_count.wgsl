// expect: reject 3:26 user-declared functions cannot be called at module-scope
fn g() -> u32 { return 1; }
struct S { a: array<f32, g()> }
