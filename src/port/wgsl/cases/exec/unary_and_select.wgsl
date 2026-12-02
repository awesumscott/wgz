// expect: accept
// run neg_i(5) = -5
// run neg_i(-2147483648) = -2147483648
// run neg_f(2.5) = -2.5
// run vneg((1.0, -2.0, 0.5)) = (-1.0, 2.0, -0.5)
// run vneg_i((7, -7)) = (-7, 7)
// run not_b(true) = false
// run not_v((true, false)) = (false, true)
// run comp_i(0) = -1
// run comp_u(4042322160u) = 252645135u
// run vcomp((1, -1)) = (-2, 0)
// run sel_f(1.0, 2.0, true) = 2.0
// run sel_f(1.0, 2.0, false) = 1.0
// run sel_u(1u, 2u, true) = 2u
// run sel_b(true, false, true) = false
// run sel_v((1, 2, 3), (4, 5, 6), (true, false, true)) = (4, 2, 6)
// run sel_vs((1.0, 2.0), (3.0, 4.0), false) = (1.0, 2.0)
fn neg_i(a: i32) -> i32 { return -a; }
fn neg_f(a: f32) -> f32 { return -a; }
fn vneg(a: vec3f) -> vec3f { return -a; }
fn vneg_i(a: vec2<i32>) -> vec2<i32> { return -a; }
fn not_b(a: bool) -> bool { return !a; }
fn not_v(a: vec2<bool>) -> vec2<bool> { return !a; }
fn comp_i(a: i32) -> i32 { return ~a; }
fn comp_u(a: u32) -> u32 { return ~a; }
fn vcomp(a: vec2<i32>) -> vec2<i32> { return ~a; }
fn sel_f(f: f32, t: f32, c: bool) -> f32 { return select(f, t, c); }
fn sel_u(f: u32, t: u32, c: bool) -> u32 { return select(f, t, c); }
fn sel_b(f: bool, t: bool, c: bool) -> bool { return select(f, t, c); }
fn sel_v(f: vec3<i32>, t: vec3<i32>, c: vec3<bool>) -> vec3<i32> { return select(f, t, c); }
fn sel_vs(f: vec2f, t: vec2f, c: bool) -> vec2f { return select(f, t, c); }
