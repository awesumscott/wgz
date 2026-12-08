// expect: reject 4:14 '@blend_src' can only be used with '@location(0)'
// tint: reject  the oracle device lacks dual-source-blending
enable dual_source_blending;
struct FO { @blend_src(0) a: vec4f, @location(0) @blend_src(1) b: vec4f }
@fragment fn fs() -> FO { return FO(); }
