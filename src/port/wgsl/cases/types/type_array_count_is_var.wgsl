// expect: reject 2:39 array count must evaluate to an integer expression, but is type 'ref<function, i32, read_write>'
fn f() { var n = 3; var a: array<f32, n>; }
