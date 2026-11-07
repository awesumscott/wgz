// expect: reject 3:18 builtin function 'textureStore' does not return a value
@group(0) @binding(0) var t: texture_storage_2d<rgba8unorm, write>;
fn f() { let a = textureStore(t, vec2i(0), vec4f(0)); }
