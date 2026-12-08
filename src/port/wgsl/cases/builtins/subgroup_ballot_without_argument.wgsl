// expect: reject 4:11 no matching call to 'subgroupBallot()'
enable subgroups;
@compute @workgroup_size(1) fn main() {
  let a = subgroupBallot();
}
