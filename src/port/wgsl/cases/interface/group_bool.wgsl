// expect: reject 2:2 '@group' must be an 'i32' or 'u32' value
@group(true) @binding(0) var<uniform> u: vec4f;
