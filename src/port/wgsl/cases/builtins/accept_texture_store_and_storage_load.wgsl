// expect: accept
@group(0) @binding(0) var w: texture_storage_2d<rgba8unorm, write>;
@group(0) @binding(1) var r: texture_storage_2d<r32float, read>;
@group(0) @binding(2) var rw: texture_storage_2d<r32uint, read_write>;
@group(0) @binding(3) var wi: texture_storage_2d<rgba32sint, write>;
@group(0) @binding(4) var wu: texture_storage_2d<rgba32uint, write>;
fn f(c: vec2i, d: vec2u) {
  textureStore(w, c, vec4f(1));
  textureStore(w, d, vec4(1, 2, 3, 4));
  textureStore(w, vec2(1, 2), vec4(1.0));
  textureStore(wi, c, vec4(1, 2, 3, 4));
  textureStore(wu, c, vec4u(1u));
  textureStore(rw, d, vec4u(1u));
  let a: vec4f = textureLoad(r, c);
  let b: vec4u = textureLoad(rw, vec2(1, 2));
}
