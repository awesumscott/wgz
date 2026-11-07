// expect: reject 4:66 storage texture with 'read_write' access mode cannot be used by vertex pipeline stage
// naga: accept naga allows storage textures in the vertex stage
@group(0) @binding(0) var t: texture_storage_2d<rgba8unorm, read_write>;
@vertex fn vs() -> @builtin(position) vec4f { return textureLoad(t, vec2i(0)); }
