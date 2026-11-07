// expect: accept
@group(0) @binding(0) var a: texture_storage_2d<r8unorm, write>;
@group(0) @binding(1) var b: texture_storage_2d<rgba8unorm, read>;
@group(0) @binding(2) var c: texture_storage_2d<r32float, read_write>;
@group(0) @binding(3) var d: texture_storage_2d<rg11b10ufloat, write>;
@group(0) @binding(4) var e: texture_storage_2d<bgra8unorm, write>;
@group(0) @binding(5) var f: texture_storage_2d<rgba16float, write>;
