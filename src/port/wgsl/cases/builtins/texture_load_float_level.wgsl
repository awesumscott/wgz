// expect: reject 3:18 no matching call to 'textureLoad(texture_2d<f32>, vec2<i32>, abstract-float)'
@group(0) @binding(0) var t: texture_2d<f32>;
fn f() { let a = textureLoad(t, vec2i(0), 0.0); }
