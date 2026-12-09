// expect: reject 4:35 the delta argument of subgroupShuffleDown must be less than 128
enable subgroups;
@compute @workgroup_size(1) fn main() {
  let a = subgroupShuffleDown(1i, 128u);
}
