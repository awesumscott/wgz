// expect: reject 4:27 '@blend_src' can only be used for fragment shader output
// tint: reject  the oracle device lacks dual-source-blending
enable dual_source_blending;
struct FI { @location(0) @blend_src(0) a: vec4f, @location(1) b: vec4f }
@fragment fn fs(i: FI) -> @location(0) vec4f { return i.a; }
