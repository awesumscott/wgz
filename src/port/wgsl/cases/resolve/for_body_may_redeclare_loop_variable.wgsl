// expect: accept
fn f() {
  for (var i = 0; i < 2; i++) {
    var i = 1;
  }
  for (var i = 0; i < 2; i++) {}
}
