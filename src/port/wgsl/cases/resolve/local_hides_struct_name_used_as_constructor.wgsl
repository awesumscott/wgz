// expect: reject 5:11 cannot use 'let S' as call target
struct S { a: f32 }
fn f() {
  let S = 1;
  let y = S();
}
