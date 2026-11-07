// expect: reject 5:23 uniform storage requires that the offset of struct member 'b' of type 'A' is a multiple of 16 bytes, but 'b' of 'B' is currently at offset 4. Consider setting @align(16) on this member
// tint: accept Tint ships uniform_buffer_standard_layout, naga wants struct members on 16 bytes
struct A { x: f32 }
struct B { a: f32, b: A }
@group(0) @binding(0) var<uniform> u: B;
