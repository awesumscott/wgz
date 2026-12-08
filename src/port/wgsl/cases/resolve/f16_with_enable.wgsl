// expect: unsupported f16
// tint: reject  the oracle device lacks shader-f16
enable f16;
fn f() { let x: f16 = 1.0; }
