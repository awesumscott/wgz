// expect: unsupported f16 literal
// tint: reject  the oracle device lacks shader-f16
enable f16;
fn f() { let x = 1h; }
