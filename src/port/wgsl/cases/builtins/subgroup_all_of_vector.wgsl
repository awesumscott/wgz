// expect: reject 4:11 no matching call to 'subgroupAll(vec2<bool>)'
enable subgroups;
@compute @workgroup_size(1) fn main() {
  let a = subgroupAll(vec2<bool>(true, true));
}
