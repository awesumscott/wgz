// expect: reject 2:11 array constructor has too many elements: expected 2, found 3
const a = array<f32, 2>(1, 2, 3);
