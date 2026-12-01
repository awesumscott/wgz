// expect: reject 2:11 no matching constructor for 'mat2x2<f32>(vec3<f32>, vec3<f32>)'
const a = mat2x2<f32>(vec3f(), vec3f());
