// expect: reject 2:11 '4294967295 << 1' cannot be represented as 'u32'
const a = 0xffffffffu << 1u;
