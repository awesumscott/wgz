// expect: reject 4:33 the sourceLaneIndex argument of subgroupBroadcast must be less than 128
enable subgroups;
@compute @workgroup_size(1) fn main() {
  let a = subgroupBroadcast(1u, 128u);
}
