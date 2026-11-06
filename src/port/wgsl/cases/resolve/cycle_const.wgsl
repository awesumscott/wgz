// expect: reject 2:1 cyclic dependency found: 'a' -> 'b' -> 'a'
const a = b;
const b = a;
