// expect: accept
// tint: reject  Tint has no 64-bit integers
enable wgz_shader_int64;
fn f(a: i64, b: i64, p: u64, q: u64, v: vec2<i64>, w: vec3<u64>) {
  let x = abs(a);
  let y = min(a, b) + max(a, 3);
  let z = clamp(a, -4, 8);
  let u = min(p, q) + max(p, 3);
  let t = clamp(p, 4, 8);
  let s = max(v, vec2<i64>(1)) + abs(v);
  let r = clamp(w, vec3<u64>(1), vec3<u64>(9));
  let c = select(a, b, p < q);
  let d = select(w, w + w, vec3<bool>(true, false, true));
}
