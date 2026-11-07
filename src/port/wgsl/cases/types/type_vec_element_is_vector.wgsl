// expect: reject 2:17 vector element type must be 'bool', 'f32', 'f16', 'i32' or 'u32'
var<private> v: vec3<vec3<f32>>;
