// expect: reject 4:19 alignment must be a multiple of '8' bytes
// tint: reject  the oracle device lacks shader-f16
enable f16;
struct S { @align(4) a: vec3h }
