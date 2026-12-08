// expect: reject 5:32 index 4 out of bounds [0..3]
// naga: accept  naga does not bound a constant index into a binding array
enable wgz_binding_arrays;
@group(0) @binding(0) var t: binding_array<texture_2d<f32>, 4>;
fn f() { let x = textureLoad(t[4], vec2i(0), 0); }
