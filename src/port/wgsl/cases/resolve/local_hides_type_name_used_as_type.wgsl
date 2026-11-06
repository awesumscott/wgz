// expect: reject 4:10 cannot use 'let f32' as type
fn f() {
  let f32 = 1;
  var y: f32;
}
