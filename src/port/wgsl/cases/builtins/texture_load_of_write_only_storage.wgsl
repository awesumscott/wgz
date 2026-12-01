// expect: reject 4:18 no matching call to 'textureLoad(texture_storage_2d<rgba8unorm, write>, vec2<i32>)'
// naga: accept  naga does not reject this
@group(0) @binding(0) var t: texture_storage_2d<rgba8unorm, write>;
fn f() { let a = textureLoad(t, vec2i(0)); }
