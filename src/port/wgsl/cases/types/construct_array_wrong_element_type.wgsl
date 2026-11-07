// expect: reject 2:25 'u32' cannot be used to construct an array of 'f32'
const a = array<f32, 2>(1u, 2);
