// expect: reject 2:21 cannot initialize 'let' of type 'u32' with value of type 'i32'
fn f(c: bool) { let a: u32 = select(1, 2, c); }
