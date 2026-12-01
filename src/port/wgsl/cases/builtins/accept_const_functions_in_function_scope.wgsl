// expect: accept
fn f() {
  const a = sqrt(2.0f) + max(1.0f, 2.0f);
  const b = clamp(0.5, 0.0, 1.0);
  const c = vec3f(1, 0, 0) + cross(vec3f(1, 0, 0), vec3f(0, 1, 0));
  let d = a + b + c.x;
}
