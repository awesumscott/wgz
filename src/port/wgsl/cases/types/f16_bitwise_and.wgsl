// expect: reject 4:30 no matching overload for 'operator & (f16, f16)'
// tint: reject  the oracle device lacks shader-f16
enable f16;
fn f(x: f16) -> f16 { return x & x; }
