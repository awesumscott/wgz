// expect: reject 2:11 shift right value must be less than the bit width of the lhs, which is 32
const a = 1i >> 32u;
