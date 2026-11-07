// expect: reject 2:24 value 1.0000000000000001e+50 cannot be represented as 'f32'
const a = vec2<f32>(1, 1e50);
