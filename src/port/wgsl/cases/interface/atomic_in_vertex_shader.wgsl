// expect: reject 4:67 var with 'storage' address space and 'read_write' access mode cannot be used by vertex pipeline stage
// naga: accept  naga does not check this
@group(0) @binding(0) var<storage, read_write> s: atomic<u32>;
@vertex fn vs() -> @builtin(position) vec4f { let x = atomicLoad(&s); return vec4f(); }

