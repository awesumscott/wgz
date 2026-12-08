// expect: reject 4:17 function-scope 'var' must have a constructible type
enable wgz_binding_arrays;
@group(0) @binding(0) var t: binding_array<texture_2d<f32>, 4>;
fn f() { var x: binding_array<texture_2d<f32>, 4>; }
