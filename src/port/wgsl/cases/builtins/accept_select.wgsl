// expect: accept
fn f(c: bool, v: vec2<bool>, x: vec2f, i: u32) {
  let a = select(1, 2, c) + i32(select(1u, 2u, c)) + select(-1i, 2i, c);
  let a2 = select(1.0, 2.0, c) + select(1.5f, 2.0f, c);
  let b = select(c, !c, c);
  let d = select(x, x * 2.0, c) + select(x, x * 2.0, v);
  let e = select(v, !v, v);
}
