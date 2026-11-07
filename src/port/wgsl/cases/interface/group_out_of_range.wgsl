// expect: reject 2:8 value 4294967296 cannot be represented as 'i32'
@group(4294967296) @binding(0) var<uniform> u: vec4f;
