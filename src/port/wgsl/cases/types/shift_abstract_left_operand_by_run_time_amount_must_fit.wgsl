// expect: reject 3:24 value 3000000000 cannot be represented as 'i32'
// naga: accept (does not check the concretized operand)
fn f(c: u32) { let r = 3000000000 << c; }
