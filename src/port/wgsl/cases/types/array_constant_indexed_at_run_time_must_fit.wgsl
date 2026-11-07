// expect: reject 3:24 value 3000000000 cannot be represented as 'i32'
// naga: accept (concretizes the array lazily)
fn f(i: i32) { let x = array(1, 3000000000)[i]; }
