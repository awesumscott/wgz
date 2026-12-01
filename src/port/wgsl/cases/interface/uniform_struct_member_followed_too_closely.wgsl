// expect: reject 5:23 uniform storage requires that struct member 'a' of type 'A' is followed by at least 16 bytes, but 'b' of 'B' is 4 bytes after it. Consider setting @align(16) on the next member
// tint: accept Tint ships uniform_buffer_standard_layout, naga wants 16 bytes after a struct member
struct A { x: f32 }
struct B { a: A, b: f32 }
@group(0) @binding(0) var<uniform> u: B;
