// expect: accept
fn a() -> i32 { return 1; }
fn b(x: bool) -> i32 { if (x) { return 1; } else { return 2; } }
fn c(x: i32) -> i32 { if (x > 0) { return 1; } else if (x < 0) { return 2; } else { return 3; } }
fn d() -> i32 { return 1; return 2; }
fn e() -> i32 { { return 1; } }
fn f(n: i32) -> i32 { for (var i = 0; i < n; i++) { if (i == 3) { return i; } } return 0; }
fn g() -> i32 { for (;;) { if (true) { break; } } return 1; }
fn h() { return; }
fn i(x: bool) { if (x) { return; } }
fn j() -> f32 { return 1; }
fn k() -> vec2f { return vec2(1, 2); }
