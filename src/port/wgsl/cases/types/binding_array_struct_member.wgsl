// expect: reject 3:12 binding_array<texture_2d<f32>, 4> cannot be used as the type of a structure member
enable wgz_binding_arrays;
struct S { a: binding_array<texture_2d<f32>, 4> }
