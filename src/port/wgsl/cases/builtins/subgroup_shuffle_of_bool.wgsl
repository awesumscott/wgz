// expect: reject 4:11 no matching call to 'subgroupShuffle(bool, u32)'
enable subgroups;
@compute @workgroup_size(1) fn main(@builtin(subgroup_invocation_id) sid: u32) {
  let a = subgroupShuffle(true, sid);
}
