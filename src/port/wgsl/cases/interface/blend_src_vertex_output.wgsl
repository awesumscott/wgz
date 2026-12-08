// expect: reject 4:27 '@blend_src' can only be used for fragment shader output
// tint: reject  the oracle device lacks dual-source-blending
enable dual_source_blending;
struct VO { @location(0) @blend_src(0) a: vec4f, @builtin(position) p: vec4f }
@vertex fn vs() -> VO { return VO(); }
