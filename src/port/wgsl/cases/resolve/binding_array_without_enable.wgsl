// expect: reject 4:30 'binding_array' type used without 'wgz_binding_arrays' extension enabled
// naga: accept  naga and Tint have binding_array without a directive
// tint: accept  naga and Tint have binding_array without a directive
@group(0) @binding(0) var t: binding_array<texture_2d<f32>, 4>;
