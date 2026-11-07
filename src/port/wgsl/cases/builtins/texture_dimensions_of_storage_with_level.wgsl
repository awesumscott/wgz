// expect: reject 3:18 no matching call to 'textureDimensions(texture_storage_2d<rgba8unorm, write>, abstract-int)'
@group(0) @binding(0) var t: texture_storage_2d<rgba8unorm, write>;
fn f() { let a = textureDimensions(t, 0); }
