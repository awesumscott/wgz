// expect: reject 3:61 array count (0) must be greater than 0
enable wgz_binding_arrays;
@group(0) @binding(0) var t: binding_array<texture_2d<f32>, 0>;
