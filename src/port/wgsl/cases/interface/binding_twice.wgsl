// expect: reject 2:24 duplicate binding attribute
@group(0) @binding(0) @binding(1) var<uniform> u: vec4f;
