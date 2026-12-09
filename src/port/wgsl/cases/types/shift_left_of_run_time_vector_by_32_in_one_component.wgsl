// expect: reject 5:11 shift left value must be less than the bit width of the lhs, which is 32
@group(0) @binding(0) var<storage, read_write> o: array<i32, 2>;
@compute @workgroup_size(1) fn main() {
  let v = vec2i(o[1]);
  o[0] = (v << vec2u(1u, 32u)).x;
}
