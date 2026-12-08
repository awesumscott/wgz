// expect: reject 4:23 value 100000.0 cannot be represented as 'f16'
// tint: reject  the oracle device lacks shader-f16
enable f16;
fn f() { let a: f16 = 1e5; }
