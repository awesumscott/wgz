// expect: reject 2:1 cyclic dependency found: 'A' -> 'B' -> 'A'
struct A { b: B }
struct B { a: A }
