// expect: reject 3:10 no matching call to 'textureStore(texture_storage_2d<rgba8unorm, write>, vec2<f32>, vec4<f32>)'
@group(0) @binding(0) var t: texture_storage_2d<rgba8unorm, write>;
fn f() { textureStore(t, vec2f(0), vec4f(0)); }
