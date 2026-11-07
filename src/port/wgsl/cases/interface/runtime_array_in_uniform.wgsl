// expect: reject 2:23 variables in 'uniform' address space must have a fixed footprint
@group(0) @binding(0) var<uniform> u: array<vec4f>;
