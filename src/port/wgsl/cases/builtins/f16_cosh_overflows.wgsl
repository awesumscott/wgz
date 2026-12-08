// expect: reject 4:18 value inf cannot be represented as 'f16'
// tint: reject  the oracle device lacks shader-f16
enable f16;
fn f() { let a = cosh(12h); }
