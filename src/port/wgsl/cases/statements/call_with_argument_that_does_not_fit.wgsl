// expect: reject 3:12 value -1 cannot be represented as 'u32'
fn g(a: u32) { }
fn f() { g(-1); }
