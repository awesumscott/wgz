// expect: accept
fn f(c: bool) { let a: f32 = select(1, 2.5, c); let b: vec2f = select(vec2(1, 2), vec2(1.5, 2), c); }
