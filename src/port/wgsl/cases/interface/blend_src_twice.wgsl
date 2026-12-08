// expect: reject 4:51 '@location(0)' '@blend_src(0)' appears multiple times
// tint: reject  the oracle device lacks dual-source-blending
enable dual_source_blending;
struct FO { @location(0) @blend_src(0) a: vec4f, @location(0) @blend_src(0) b: vec4f }
@fragment fn fs() -> FO { return FO(); }
