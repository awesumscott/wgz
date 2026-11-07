// expect: reject 3:23 uniform storage requires that array elements are aligned to 16 bytes, but array element of type 'f32' has a stride of 4 bytes
// tint: accept Tint ships uniform_buffer_standard_layout, naga wants array strides of 16 bytes
@group(0) @binding(0) var<uniform> u: array<f32, 4>;
@fragment fn fs() {}
