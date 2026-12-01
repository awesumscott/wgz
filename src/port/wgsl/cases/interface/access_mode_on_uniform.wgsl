// expect: reject 2:23 only variables in <storage> address space may specify an access mode
@group(0) @binding(0) var<uniform, read_write> x: f32;
