// expect: reject 2:12 '@binding' value must be non-negative
@group(0) @binding(-1) var<uniform> u: vec4f;
