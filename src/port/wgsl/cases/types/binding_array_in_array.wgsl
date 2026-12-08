// expect: reject 3:36 binding_array<texture_2d<f32>, 2> cannot be used as an element type of an array
enable wgz_binding_arrays;
@group(0) @binding(0) var t: array<binding_array<texture_2d<f32>, 2>, 2>;
