// expect: unsupported f16 literal
// naga: reject  the oracle device lacks shader-f16
// tint: reject  the oracle device lacks shader-f16
enable f16;
fn f() { let x = 1h; }
