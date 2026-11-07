// expect: accept
@group(0) @binding(0) var<storage> x: array<f32>;
@group(0) @binding(1) var t: texture_storage_2d<rgba8unorm, read>;
@vertex fn vs() -> @builtin(position) vec4f { return vec4f(x[0]) + textureLoad(t, vec2i(0)); }
