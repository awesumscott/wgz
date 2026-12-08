// expect: reject 4:38 no matching overload for 'operator + (f16, f32)'
// tint: reject  the oracle device lacks shader-f16
enable f16;
fn f(x: f16, y: f32) -> f16 { return x + y; }
