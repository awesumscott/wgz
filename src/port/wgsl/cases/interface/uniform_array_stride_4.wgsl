// expect: reject 4:23 uniform storage requires that array elements are aligned to 16 bytes, but array element of type 'f32' has a stride of 4 bytes
// tint: accept  Tint ships uniform_buffer_standard_layout; naga requires 16-byte array strides in uniform
struct U { a: array<f32, 4> }
@group(0) @binding(0) var<uniform> u: U;
@fragment fn fs() -> @location(0) vec4f { return vec4f(u.a[0]); }
