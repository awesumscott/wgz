// expect: accept
// tint: reject  Tint has no 64-bit integers
enable wgz_shader_int64;
fn f(a: i32, b: u32, c: f32, d: bool, e: i64, g: u64, h: vec2<i32>, k: vec2<f32>) {
  let a1 = i64(a);
  let a2 = u64(a);
  let b1 = i64(b);
  let b2 = u64(b);
  let c1 = i64(c);
  let c2 = u64(c);
  let d1 = i64(d);
  let d2 = u64(d);
  let e1 = i32(e);
  let e2 = u32(e);
  let e3 = f32(e);
  let e4 = bool(e);
  let e5 = u64(e);
  let g1 = i32(g);
  let g2 = u32(g);
  let g3 = f32(g);
  let g4 = bool(g);
  let g5 = i64(g);
  let v1 = vec2<i64>(h);
  let v2 = vec2<u64>(k);
  let v3 = vec2<i32>(v1);
  let v4 = vec2f(v2);
}
