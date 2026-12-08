// expect: reject 5:14 binding_array<texture_2d<f32>, 4> cannot be used as the type of a 'let'
// naga: accept  naga takes a binding array in a let
enable wgz_binding_arrays;
@group(0) @binding(0) var t: binding_array<texture_2d<f32>, 4>;
fn f() { let a = t; }
