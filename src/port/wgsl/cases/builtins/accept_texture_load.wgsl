// expect: accept
@group(0) @binding(0) var t: texture_2d<f32>;
@group(0) @binding(1) var ti: texture_2d<i32>;
@group(0) @binding(2) var tu: texture_2d<u32>;
fn f(c: vec2i, d: vec2u, l: i32, m: u32) {
  let a: vec4f = textureLoad(t, c, l);
  let b: vec4i = textureLoad(ti, d, m);
  let e: vec4u = textureLoad(tu, vec2(1, 2), 0);
  let g = textureLoad(t, c, 0u) + textureLoad(t, vec2u(1, 2), 0i);
}
