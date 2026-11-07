// expect: reject 3:15 type mismatch for argument 2 in call to 'g', expected 'vec2<f32>', got 'vec2<u32>'
fn g(a: f32, b: vec2f) { }
fn f() { g(1, vec2u()); }
