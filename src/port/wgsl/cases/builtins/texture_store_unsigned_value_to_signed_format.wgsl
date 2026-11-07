// expect: reject 3:10 no matching call to 'textureStore(texture_storage_2d<rgba32sint, write>, vec2<i32>, vec4<u32>)'
@group(0) @binding(0) var t: texture_storage_2d<rgba32sint, write>;
fn f() { textureStore(t, vec2i(0), vec4u(1, 2, 3, 4)); }
