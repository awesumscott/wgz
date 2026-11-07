// expect: reject 2:11 no matching constructor for 'vec4<f32>(vec3<f32>, u32)'
const a = vec4f(vec3f(), 1u);
