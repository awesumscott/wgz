// expect: accept
@group(0) @binding(0) var<storage, read_write> a: array<f32, 100000>;
@compute @workgroup_size(1) fn main() { }
