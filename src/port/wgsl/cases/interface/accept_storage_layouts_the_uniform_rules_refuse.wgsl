// expect: accept
struct A { x: f32 }
struct B { a: f32, b: A, c: array<A, 2> }
@group(0) @binding(0) var<storage> s: B;
@group(0) @binding(1) var<storage, read_write> t: array<array<f32, 3>, 4>;
@group(0) @binding(2) var<storage> u: array<A, 2>;
