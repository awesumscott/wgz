// expect: reject 4:11 '-2147483648 / -1' cannot be represented as 'i32'
// naga: accept
// naga accepts MIN / -1.
const a = (-2147483647i - 1i) / -1i;
