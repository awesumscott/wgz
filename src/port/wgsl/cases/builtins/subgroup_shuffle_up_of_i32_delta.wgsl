// expect: reject 4:11 no matching call to 'subgroupShuffleUp(i32, i32)'
enable subgroups;
@compute @workgroup_size(1) fn main() {
  let a = subgroupShuffleUp(1i, 1i);
}
