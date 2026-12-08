// expect: reject 4:42 index must be of type 'i32' or 'u32', found: 'f16'
// tint: reject  the oracle device lacks shader-f16
enable f16;
fn f(a: vec4f, i: f16) -> f32 { return a[i]; }
