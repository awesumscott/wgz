// expect: reject 2:41 discard statement cannot be used in compute pipeline stage
@compute @workgroup_size(1) fn main() { discard; }
