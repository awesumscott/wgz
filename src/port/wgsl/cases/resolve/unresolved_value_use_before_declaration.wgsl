// expect: reject 3:3 unresolved value 'x'
fn f() {
  x = 1;
  var x = 0;
}
