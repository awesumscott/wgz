// expect: accept
@group(0) @binding(0) var<storage, read_write> o: array<i32, 2>;
@compute @workgroup_size(1) fn main() {
  let v = vec2i(o[1]);
  o[0] = (o[1] << 31u) + (v >> vec2u(1u, 31u)).x;
  o[1] <<= 31u;
}
