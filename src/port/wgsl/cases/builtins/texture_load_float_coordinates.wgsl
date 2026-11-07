// expect: reject 3:18 no matching call to 'textureLoad(texture_2d<f32>, vec2<f32>, abstract-int)'
@group(0) @binding(0) var t: texture_2d<f32>;
fn f() { let a = textureLoad(t, vec2f(0), 0); }
