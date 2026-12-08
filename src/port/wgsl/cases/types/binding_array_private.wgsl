// expect: reject 3:1 variables of type 'binding_array<texture_2d<f32>, 4>' must not specify an address space
enable wgz_binding_arrays;
var<private> t: binding_array<texture_2d<f32>, 4>;
