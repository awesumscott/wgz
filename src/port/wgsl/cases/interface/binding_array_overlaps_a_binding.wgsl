// expect: reject 6:23 entry point 'cs' references multiple variables that use the same resource binding '@group(0)', '@binding(2)'
// tint: accept  WGSL has no binding ranges; wgz gives a binding array the bindings of its elements
// naga: accept  WGSL has no binding ranges; wgz gives a binding array the bindings of its elements
enable wgz_binding_arrays;
@group(0) @binding(0) var t: binding_array<texture_2d<f32>, 4>;
@group(0) @binding(2) var u: texture_2d<f32>;
@compute @workgroup_size(1) fn cs() { let x = textureLoad(t[1], vec2i(0), 0) + textureLoad(u, vec2i(0), 0); }
