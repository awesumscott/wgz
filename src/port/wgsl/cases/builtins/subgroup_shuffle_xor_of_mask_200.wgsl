// expect: reject 4:34 the mask argument of subgroupShuffleXor must be less than 128
enable subgroups;
@compute @workgroup_size(1) fn main() {
  let a = subgroupShuffleXor(1i, 200u);
}
