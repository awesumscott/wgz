// expect: reject 4:10 shift right value must be less than the bit width of the lhs, which is 32
@group(0) @binding(0) var<storage, read_write> o: array<u32, 2>;
@compute @workgroup_size(1) fn main() {
  o[0] = o[1] >> 33u;
}
