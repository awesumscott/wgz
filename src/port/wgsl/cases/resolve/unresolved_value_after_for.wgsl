// expect: reject 4:11 unresolved value 'i'
fn f() {
  for (var i = 0; i < 2; i++) {}
  let k = i;
}
