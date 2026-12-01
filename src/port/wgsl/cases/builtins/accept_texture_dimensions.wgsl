// expect: accept
@group(0) @binding(0) var t: texture_2d<f32>;
@group(0) @binding(1) var w: texture_storage_2d<rgba8unorm, write>;
fn f(l: i32, m: u32) {
  let a: vec2u = textureDimensions(t);
  let b = textureDimensions(t, l) + textureDimensions(t, m) + textureDimensions(t, 1);
  let c: vec2<u32> = textureDimensions(w);
}
