// expect: accept
fn f() {
  let a = mix(1.0f, 2.0f, 0.5f);
  let b = smoothstep(0.0f, 1.0f, 0.5f);
  let c = reflect(vec2f(1.0), vec2f(0.0, 1.0));
  let d = reflect(vec2(1.0, 2.0), vec2(0.0, 1.0));
}
