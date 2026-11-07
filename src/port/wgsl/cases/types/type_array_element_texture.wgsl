// expect: reject 2:36 texture_2d<f32> cannot be used as an element type of an array
@group(0) @binding(0) var s: array<texture_2d<f32>, 2>;
