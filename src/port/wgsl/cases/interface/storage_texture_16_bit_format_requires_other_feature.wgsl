// expect: reject 4:49 texel format 'rg16unorm' requires the texture_formats_tier1 language feature, which is not allowed in the current environment
// tint: accept Tint takes 16-bit normalized storage formats without `requires`, naga needs a device capability
requires readonly_and_readwrite_storage_textures;
@group(0) @binding(0) var t: texture_storage_2d<rg16unorm, write>;
