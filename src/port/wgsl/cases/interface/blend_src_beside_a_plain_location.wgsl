// expect: reject 5:11 use of '@blend_src' requires all the output '@location' attributes of the entry point to be paired with a '@blend_src' attribute
// tint: reject  the oracle device lacks dual-source-blending
enable dual_source_blending;
struct FO { @location(0) @blend_src(0) a: vec4f, @location(0) @blend_src(1) b: vec4f, @location(1) c: vec4f }
@fragment fn fs() -> FO { return FO(); }
