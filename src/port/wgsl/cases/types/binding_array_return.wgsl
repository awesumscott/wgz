// expect: reject 3:11 function return type must be a constructible type
enable wgz_binding_arrays;
fn f() -> binding_array<texture_2d<f32>, 2> {}
