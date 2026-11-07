// expect: accept
struct S { a: array<f32, 268435456> }
struct T { @size(1073741824) a: f32 }
@group(0) @binding(0) var<storage> u: S;
@group(0) @binding(1) var<storage> v: T;
