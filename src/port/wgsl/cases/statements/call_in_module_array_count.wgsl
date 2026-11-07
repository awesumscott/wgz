// expect: reject 3:28 user-declared functions cannot be called at module-scope
fn g() -> u32 { return 1; }
var<private> a: array<f32, g()>;
