// expect: reject 3:14 cannot initialize 'let' of type 'i32' with value of type 'u32'
@group(0) @binding(0) var<storage> h: array<u32>;
fn f() { let n: i32 = arrayLength(&h); }
