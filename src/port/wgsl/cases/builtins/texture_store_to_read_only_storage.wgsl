// expect: reject 4:10 no matching call to 'textureStore(texture_storage_2d<r32float, read>, vec2<i32>, vec4<f32>)'
// naga: accept  naga does not reject this
@group(0) @binding(0) var t: texture_storage_2d<r32float, read>;
fn f() { textureStore(t, vec2i(0), vec4f(0)); }
