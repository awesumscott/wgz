// expect: reject 4:30 'binding_array' requires 2 template arguments
// naga: accept  naga has runtime-sized binding arrays
enable wgz_binding_arrays;
@group(0) @binding(0) var t: binding_array<texture_2d<f32>>;
