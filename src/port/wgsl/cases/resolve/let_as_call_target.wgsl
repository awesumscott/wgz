// expect: reject 4:3 cannot use 'let a' as call target
fn f() {
  let a = 1;
  a();
}
