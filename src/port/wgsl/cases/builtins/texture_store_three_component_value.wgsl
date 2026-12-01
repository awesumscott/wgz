// expect: reject 3:10 no matching call to 'textureStore(texture_storage_2d<rgba8unorm, write>, vec2<i32>, vec3<f32>)'
@group(0) @binding(0) var t: texture_storage_2d<rgba8unorm, write>;
fn f() { textureStore(t, vec2i(0), vec3f(0)); }
