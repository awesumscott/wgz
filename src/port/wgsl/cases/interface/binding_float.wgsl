// expect: reject 2:12 '@binding' must be an 'i32' or 'u32' value
@group(0) @binding(1.5) var<uniform> u: vec4f;
