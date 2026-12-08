// expect: reject 4:34 value 70000.0 cannot be represented as 'f16'
// tint: reject  the oracle device lacks shader-f16
enable f16;
fn f(x: f16) -> f16 { return x + 70000.0; }
