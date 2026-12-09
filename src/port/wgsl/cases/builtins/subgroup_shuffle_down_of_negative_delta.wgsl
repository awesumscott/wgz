// expect: reject 4:35 value -1 cannot be represented as 'u32'
enable subgroups;
@compute @workgroup_size(1) fn main() {
  let a = subgroupShuffleDown(1i, -1);
}
