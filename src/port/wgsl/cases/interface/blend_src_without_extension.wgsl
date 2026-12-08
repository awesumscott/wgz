// expect: reject 2:27 use of '@blend_src' requires enabling extension 'dual_source_blending'
struct FO { @location(0) @blend_src(0) a: vec4f, @location(0) @blend_src(1) b: vec4f }
@fragment fn fs() -> FO { return FO(); }
