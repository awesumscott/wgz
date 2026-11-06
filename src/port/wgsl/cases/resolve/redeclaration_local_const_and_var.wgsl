// expect: reject 4:3 redeclaration of 'a'
fn f() {
  const a = 1;
  var a = 2;
}
