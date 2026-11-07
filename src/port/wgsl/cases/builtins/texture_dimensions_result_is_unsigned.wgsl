// expect: reject 3:14 cannot initialize 'let' of type 'vec2<i32>' with value of type 'vec2<u32>'
@group(0) @binding(0) var t: texture_2d<f32>;
fn f() { let a: vec2<i32> = textureDimensions(t); }
