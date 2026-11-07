// expect: reject 3:18 no matching call to 'textureDimensions(texture_2d<f32>, abstract-int, abstract-int)'
@group(0) @binding(0) var t: texture_2d<f32>;
fn f() { let a = textureDimensions(t, 0, 1); }
