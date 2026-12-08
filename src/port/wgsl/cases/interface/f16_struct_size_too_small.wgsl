// expect: reject 4:13 '@size' must be at least as big as the type's size (6)
// tint: reject  the oracle device lacks shader-f16
enable f16;
struct S { @size(4) a: vec3h }
