// expect: accept
fn f(c: f32, x: vec3f) {
  let a = atan2(c, 1.0) + pow(c, 2.0) + step(0.5, c) + smoothstep(0.0, 1.0, c) + mix(c, 1.0, 0.25);
  let b = atan2(x, x) + pow(x, x) + step(x, x) + smoothstep(x, x, x) + mix(x, x, x) + mix(x, x, c) + mix(x, vec3f(1), 0.5);
}
