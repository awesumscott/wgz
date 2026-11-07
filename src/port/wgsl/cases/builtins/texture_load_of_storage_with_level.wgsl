// expect: reject 3:18 no matching call to 'textureLoad(texture_storage_2d<r32float, read>, vec2<i32>, abstract-int)'
@group(0) @binding(0) var t: texture_storage_2d<r32float, read>;
fn f() { let a = textureLoad(t, vec2i(0), 0); }
