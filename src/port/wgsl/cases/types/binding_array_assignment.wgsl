// expect: reject 4:15 storage type of assignment must be constructible
enable wgz_binding_arrays;
@group(0) @binding(0) var t: binding_array<texture_2d<f32>, 4>;
fn f() { t[1] = t[2]; }
