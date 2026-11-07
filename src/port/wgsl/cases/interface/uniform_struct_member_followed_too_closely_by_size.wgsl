// expect: reject 5:23 uniform storage requires that struct member 'a' of type 'A' is followed by at least 16 bytes, but 'b' of 'B' is 8 bytes after it. Consider setting @align(16) on the next member
// tint: accept Tint ships uniform_buffer_standard_layout, naga wants 16 bytes after a struct member
struct A { x: f32, y: f32 }
struct B { a: A, @size(16) b: f32 }
@group(0) @binding(0) var<uniform> u: B;
