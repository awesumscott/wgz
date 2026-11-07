// expect: reject 4:23 uniform storage requires that the offset of struct member 'b' of type 'array<mat2x2<f32>, 2>' is a multiple of 16 bytes, but 'b' of 'B' is currently at offset 8. Consider setting @align(16) on this member
// tint: accept Tint ships uniform_buffer_standard_layout, naga wants array members on 16 bytes
struct B { a: vec2f, b: array<mat2x2f, 2> }
@group(0) @binding(0) var<uniform> u: B;
