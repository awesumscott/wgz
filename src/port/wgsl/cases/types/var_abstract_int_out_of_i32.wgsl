// expect: reject 3:18 value 4294967296 cannot be represented as 'i32'
// naga: accept
fn f() { var a = 4294967296; }
