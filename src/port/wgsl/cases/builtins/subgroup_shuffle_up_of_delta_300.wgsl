// expect: reject 4:33 the delta argument of subgroupShuffleUp must be less than 128
enable subgroups;
@compute @workgroup_size(1) fn main() {
  let a = subgroupShuffleUp(1i, 300u);
}
