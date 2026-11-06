// expect: reject 2:1 cyclic dependency found: 'S' -> 'S'
struct S { s: S }
