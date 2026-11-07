// expect: reject 2:2 '@group' value must be non-negative
@group(-1) @binding(0) var<uniform> u: vec4f;
