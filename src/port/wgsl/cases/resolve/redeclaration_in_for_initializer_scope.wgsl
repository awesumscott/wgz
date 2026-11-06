// expect: reject 3:44 redeclaration of 'j'
fn f() {
  for (var i = 0; i < 2; i++) { let j = 1; var j = 2; }
}
