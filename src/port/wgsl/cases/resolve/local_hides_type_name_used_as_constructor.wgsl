// expect: reject 4:11 cannot use 'let f32' as call target
fn f() {
  let f32 = 1;
  let y = f32(2);
}
