// expect: reject 2:30 'texture_storage_2d' requires 2 template arguments
@group(0) @binding(0) var t: texture_storage_2d<r32float, write, write>;
