// expect: reject 5:18 no matching call to 'textureStore(texture_storage_2d<rgba16float, write>, vec2<i32>, vec4<f16>)'
// tint: reject  the oracle device lacks shader-f16
enable f16;
@group(0) @binding(0) var t: texture_storage_2d<rgba16float, write>;
fn f(v: vec4h) { textureStore(t, vec2i(0), v); }
