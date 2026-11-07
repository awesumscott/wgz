// expect: reject 4:23 uniform storage requires that array elements are aligned to 16 bytes, but array element of type 'A' has a stride of 4 bytes
// tint: accept Tint ships uniform_buffer_standard_layout, naga wants array strides of 16 bytes
struct A { x: f32 }
@group(0) @binding(0) var<uniform> u: array<A, 2>;
