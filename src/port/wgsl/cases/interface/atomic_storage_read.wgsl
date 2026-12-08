// expect: reject 3:23 atomic variables in 'storage' address space must have 'read_write' access mode
// naga: accept  naga does not check this
@group(0) @binding(0) var<storage, read> u: atomic<u32>;

