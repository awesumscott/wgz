// expect: reject 4:30 texture_2d<type>: type must be f32, i32 or u32
// tint: reject  the oracle device lacks shader-f16
enable f16;
@group(0) @binding(0) var t: texture_2d<f16>;
