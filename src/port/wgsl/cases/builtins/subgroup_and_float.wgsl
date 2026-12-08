// expect: reject 4:11 no matching call to 'subgroupAnd(abstract-float)'
enable subgroups;
@compute @workgroup_size(1) fn main() {
  let a = subgroupAnd(1.5);
}
