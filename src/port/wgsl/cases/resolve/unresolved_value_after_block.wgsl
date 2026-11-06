// expect: reject 4:11 unresolved value 'a'
fn f() {
  { let a = 1; }
  let b = a;
}
