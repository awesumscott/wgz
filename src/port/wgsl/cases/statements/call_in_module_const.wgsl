// expect: reject 3:11 user-declared functions cannot be called at module-scope
fn g(a: f32) -> f32 { return a; }
const c = g(1.0);
