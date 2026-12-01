// expect: reject 3:49 texel format 'rgba16unorm' requires the 'texture_formats_tier1' feature
// tint: accept Tint takes 16-bit normalized storage formats, naga needs a device capability
@group(0) @binding(0) var t: texture_storage_2d<rgba16unorm, write>;
