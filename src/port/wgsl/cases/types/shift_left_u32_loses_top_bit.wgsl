// expect: reject 2:11 '2147483648 << 1' cannot be represented as 'u32'
const a = 0x80000000u << 1u;
