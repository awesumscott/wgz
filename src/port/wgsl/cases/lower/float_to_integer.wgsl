// expect: accept
// run toi(3.9) = 3
// run toi(-3.9) = -3
// run toi(3000000000.0) = 2147483647
// run toi(-3000000000.0) = -2147483648
// run toi(2147483520.0) = 2147483520
// run toi(nan) = 0
// run tou(-5.0) = 0u
// run tou(5000000000.0) = 4294967295u
// run tou(4294967040.0) = 4294967040u
// run tou(2.5) = 2u
// run vtoi((1.5, -10000000000.0)) = (1, -2147483648)
fn toi(x: f32) -> i32 { return i32(x); }
fn tou(x: f32) -> u32 { return u32(x); }
fn vtoi(x: vec2f) -> vec2i { return vec2i(x); }
