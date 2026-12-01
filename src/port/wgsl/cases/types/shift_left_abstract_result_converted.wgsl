// expect: reject 2:16 value 1099511627776 cannot be represented as 'u32'
const a: u32 = 1 << 40u;
