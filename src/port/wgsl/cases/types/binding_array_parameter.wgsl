// expect: unsupported binding_array parameter
// naga: reject  naga takes no binding_array parameter
enable wgz_binding_arrays;
fn f(a: binding_array<texture_2d<f32>, 2>) {}
