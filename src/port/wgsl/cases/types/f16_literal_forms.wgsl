// expect: accept
// tint: reject  the oracle device lacks shader-f16
enable f16;
const a = array(0h, 1h, 1.5h, .5h, 2.h, 1e2h, 6.5e-1h, 65504h, 1e-8h);
fn f() -> f16 { return a[0]; }
