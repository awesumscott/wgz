// expect: reject 2:11 '-9223372036854775808 / -1' cannot be represented as 'abstract-int'
const a = (-9223372036854775807 - 1) / -1;
