// expect: reject 2:12 duplicate group attribute
@group(0) @group(1) @binding(0) var<uniform> u: vec4f;
