// expect: reject 2:36 sampler cannot be used as an element type of an array
@group(0) @binding(0) var s: array<sampler, 2>;
