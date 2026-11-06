// expect: reject 3:1 cyclic dependency found: 'a' -> 'b' -> 'a'
const c = a;
const a = b;
const b = a;
