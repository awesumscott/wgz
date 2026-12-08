// expect: reject 4:30 return statement type must match its function return type, returned 'f32', expected 'f16'
// tint: reject  the oracle device lacks shader-f16
enable f16;
fn f() -> f16 { let x = 1.0; return x; }
