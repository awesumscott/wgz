// expect: reject 4:32 no matching constructor for 'vec2(f16, f32)'
// tint: reject  the oracle device lacks shader-f16
enable f16;
fn f(x: f16, y: f32) { let v = vec2(x, y); }
