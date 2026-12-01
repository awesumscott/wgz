// expect: reject 3:1 struct size (0x40000004) must not exceed 0x40000000 bytes
// tint: accept Tint allows structs up to 0xffffffff bytes, naga up to 1 GiB
struct S { @size(1073741825) a: f32 }
