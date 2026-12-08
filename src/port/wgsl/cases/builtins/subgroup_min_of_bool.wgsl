// expect: reject 4:11 no matching call to 'subgroupMin(bool)'
enable subgroups;
@compute @workgroup_size(1) fn main() {
  let a = subgroupMin(true);
}
