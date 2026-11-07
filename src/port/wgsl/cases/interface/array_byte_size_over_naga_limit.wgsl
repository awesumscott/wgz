// expect: reject 3:50 array byte size (0x40000004) must not exceed 0x40000000 bytes
// tint: accept Tint allows arrays up to 0xffffffff bytes, naga up to 1 GiB
@group(0) @binding(0) var<storage> u: array<f32, 268435457>;
