// expect: reject 4:33 the 'sourceLaneIndex' argument of 'subgroupBroadcast' must be a const-expression
enable subgroups;
@compute @workgroup_size(1) fn main(@builtin(subgroup_invocation_id) sid: u32) {
  let a = subgroupBroadcast(1u, sid);
}
