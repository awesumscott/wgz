// expect: reject 3:10 no matching call to 'textureStore(texture_2d<f32>, vec2<i32>, vec4<f32>)'
@group(0) @binding(0) var t: texture_2d<f32>;
fn f() { textureStore(t, vec2i(0), vec4f(0)); }
