// expect: reject 2:23 type 'vec2<bool>' cannot be used in address space 'storage' as it is non-host-shareable
struct S { a: f32, b: vec2<bool> }
@group(0) @binding(0) var<storage> x: S;
