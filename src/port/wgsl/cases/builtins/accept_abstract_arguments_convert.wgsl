// expect: accept
fn f(a: u32, b: f32, c: vec2f) {
  let r0 = max(a, 3) + min(2, a) + clamp(a, 0, 10);
  let r1 = max(b, 3) + min(2.5, b) + clamp(b, 0, 1) + sin(1) + sqrt(4) + pow(2, 3.0);
  let r2 = max(c, vec2(1, 2)) + sin(vec2(1, 2)) + mix(c, vec2(1), 0.5) + clamp(c, vec2(0), vec2(1));
  let r3 = max(1, 2.5) + f32(max(1, 2u)) + f32(abs(-1)) + abs(-2.5) + f32(abs(-3i));
}
