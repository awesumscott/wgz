// expect: reject 4:60 storage texture with 'write' access mode cannot be used by vertex pipeline stage
// naga: accept naga allows storage textures in the vertex stage
@group(0) @binding(0) var t: texture_storage_2d<rgba8unorm, write>;
@vertex fn vs() -> @builtin(position) vec4f { textureStore(t, vec2i(0), vec4f()); return vec4f(); }
