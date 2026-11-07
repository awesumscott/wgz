// expect: reject 2:39 type 'texture_2d<f32>' cannot be used in address space 'uniform' as it is non-host-shareable
@group(0) @binding(0) var<uniform> x: texture_2d<f32>;
