// expect: reject 4:32 no matching call to 'max(f16, f32)'
// tint: reject  the oracle device lacks shader-f16
enable f16;
fn f(x: f16, y: f32) { let z = max(x, y); }
