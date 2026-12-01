// expect: reject 3:38 const initializer requires a const-expression, but expression is a runtime-expression
@group(0) @binding(0) var t: texture_2d<f32>;
fn f() { const a = textureDimensions(t); }
