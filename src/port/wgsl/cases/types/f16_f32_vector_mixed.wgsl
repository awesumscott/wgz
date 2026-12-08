// expect: reject 4:40 no matching constructor for 'vec2<f16>(f32, f16)'
// tint: reject  the oracle device lacks shader-f16
enable f16;
fn f(x: f16, y: f32) -> vec2h { return vec2h(y, x); }
