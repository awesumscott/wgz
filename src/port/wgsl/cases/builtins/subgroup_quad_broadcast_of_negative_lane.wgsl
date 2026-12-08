// expect: reject 4:29 the id argument of quadBroadcast must be greater than or equal to zero
enable subgroups;
@compute @workgroup_size(1) fn main() {
  let a = quadBroadcast(1u, -1);
}
