// expect: accept
fn f() -> i32 {
  let a = 1;
  {
    let a = a + 1;
    let b = a;
  }
  return a;
}
