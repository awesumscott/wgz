// expect: reject 2:1 cyclic dependency found: 'S' -> 'S'
struct S { a: array<S, 2> }
