// expect: accept
fn f(c: bool) { let a: i32 = select(1, 2, c); let b: f32 = select(1.0, 2.0, c); }
