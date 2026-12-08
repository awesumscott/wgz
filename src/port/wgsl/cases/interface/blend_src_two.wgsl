// expect: reject 4:27 '@blend_src' value must be zero or one
// tint: reject  the oracle device lacks dual-source-blending
enable dual_source_blending;
struct FO { @location(0) @blend_src(2) a: vec4f, @location(0) @blend_src(1) b: vec4f }
@fragment fn fs() -> FO { return FO(); }
