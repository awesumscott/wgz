// expect: reject 4:7 redeclaration of 'a'
fn f() {
  let a = 1;
  let a = 2;
}
