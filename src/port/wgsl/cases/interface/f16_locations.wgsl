// expect: accept
// tint: reject  the oracle device lacks shader-f16
enable f16;
struct VO { @builtin(position) p: vec4f, @location(0) c: vec4h, @location(1) h: f16, @location(2) @interpolate(flat) n: vec2h }
@vertex fn vs(@location(0) a: vec3h, @location(1) b: f16) -> VO { return VO(vec4f(vec3f(a), 1.0), vec4h(a, b), b, a.xy); }
struct FO { @location(0) c: vec4h, @location(1) d: f16 }
@fragment fn fs(v: VO) -> FO { return FO(v.c * v.h + vec4h(v.n, 0, 0), v.h); }
