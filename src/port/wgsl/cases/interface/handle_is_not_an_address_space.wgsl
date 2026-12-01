// expect: reject 2:27 unresolved address space 'handle'
@group(0) @binding(0) var<handle> x: texture_2d<f32>;
