// expect: reject 4:11 no matching call to 'subgroupShuffleDown(i32, i32)'
enable subgroups;
@compute @workgroup_size(1) fn main() {
  let a = subgroupShuffleDown(1i, 1i);
}
