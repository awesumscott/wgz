// expect: reject 2:51 type 'texture_2d<f32>' cannot be used in address space 'storage' as it is non-host-shareable
@group(0) @binding(0) var<storage, read_write> x: texture_2d<f32>;
