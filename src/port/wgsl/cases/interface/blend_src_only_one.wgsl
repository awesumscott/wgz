// expect: reject 5:11 use of '@blend_src' requires both '@blend_src(0)' and '@blend_src(1)'
// tint: reject  the oracle device lacks dual-source-blending
enable dual_source_blending;
struct FO { @location(0) @blend_src(0) a: vec4f }
@fragment fn fs() -> FO { return FO(); }
