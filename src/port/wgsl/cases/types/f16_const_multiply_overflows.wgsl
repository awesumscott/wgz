// expect: reject 4:18 '300.0 * 300.0' cannot be represented as 'f16'
// tint: reject  the oracle device lacks shader-f16
enable f16;
fn f() { let a = vec2h(300h, 1h) * 300h; }
