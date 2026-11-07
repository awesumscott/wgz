// expect: reject 3:23 entry point 'fs' references multiple variables that use the same resource binding '@group(0)', '@binding(0)'
@group(0) @binding(0) var t: texture_2d<f32>;
@group(0) @binding(0) var s: sampler;
@fragment fn fs() -> @location(0) vec4f { return textureSample(t, s, vec2f()); }
