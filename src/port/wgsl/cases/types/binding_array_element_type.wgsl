// expect: reject 3:30 binding_array element type must be a sampled texture type
enable wgz_binding_arrays;
@group(0) @binding(0) var t: binding_array<f32, 2>;
