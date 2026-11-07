// expect: accept
fn f(a: i32, b: u32, c: f32, v: vec3i, w: vec3u, x: vec3f) {
  let r0 = abs(a) + abs(v.x) + i32(abs(b)) + i32(abs(c)) + i32(abs(x).x);
  let r1 = min(a, 2) + max(v, vec3i(1)).y + i32(min(b, 3u)) + i32(max(w, vec3u(7u)).z) + i32(min(c, 1.5)) + i32(max(x, vec3f(0)).x);
  let r2 = clamp(a, -1, 1) + clamp(v, vec3i(0), vec3i(9)).z + i32(clamp(b, 1u, 5u)) + i32(clamp(w, vec3u(1u), vec3u(2u)).x) + i32(clamp(c, 0.0, 1.0)) + i32(clamp(x, vec3f(0), vec3f(1)).y);
}
