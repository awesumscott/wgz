// expect: reject 2:26 index must be of type 'i32' or 'u32', found: 'f32'
const a = array(1, 2, 3)[1.0];
