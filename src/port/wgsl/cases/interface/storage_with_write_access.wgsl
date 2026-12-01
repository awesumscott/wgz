// expect: reject 2:23 access mode 'write' is not valid for the 'storage' address space
@group(0) @binding(0) var<storage, write> x: f32;
