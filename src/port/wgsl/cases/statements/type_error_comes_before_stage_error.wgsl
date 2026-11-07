// expect: reject 3:14 cannot initialize 'let' of type 'i32' with value of type 'u32'
@compute @workgroup_size(1) fn main() { discard; }
fn g() { let x: i32 = 1u; }
