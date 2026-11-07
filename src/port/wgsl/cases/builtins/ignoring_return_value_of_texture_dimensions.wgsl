// expect: reject 3:10 ignoring return value of builtin 'textureDimensions'
@group(0) @binding(0) var t: texture_2d<f32>;
fn f() { textureDimensions(t); }
