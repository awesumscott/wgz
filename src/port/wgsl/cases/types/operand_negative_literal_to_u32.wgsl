// expect: reject 2:36 value -1 cannot be represented as 'u32'
fn f() { const a = 1u; let d = a + -1; }
