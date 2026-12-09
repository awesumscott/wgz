// expect: reject 5:10 shift left value must be less than the bit width of the lhs, which is 32
@group(0) @binding(0) var<storage, read_write> o: array<i32, 2>;
@compute @workgroup_size(1) fn main() {
  const k = 40u;
  o[0] = o[1] << k;
}
