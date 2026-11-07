// expect: reject 2:28 array count (0) must be greater than 0
var<private> a: array<f32, min(0, 1)>;
