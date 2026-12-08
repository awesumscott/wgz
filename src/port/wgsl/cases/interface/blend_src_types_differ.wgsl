// expect: reject 5:11 '@blend_src(0)' and '@blend_src(1)' must have the same type
// tint: reject  the oracle device lacks dual-source-blending
enable dual_source_blending;
struct FO { @location(0) @blend_src(0) a: vec4f, @location(0) @blend_src(1) b: vec3f }
@fragment fn fs() -> FO { return FO(); }
