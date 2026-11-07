// expect: reject 3:14 cannot initialize 'let' of type 'vec4<f32>' with value of type 'vec4<u32>'
@group(0) @binding(0) var t: texture_2d<u32>;
fn f() { let a: vec4<f32> = textureLoad(t, vec2i(0), 0); }
