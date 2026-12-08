// expect: reject 4:29 the 'id' argument of 'quadBroadcast' must be a const-expression
enable subgroups;
@compute @workgroup_size(1) fn main(@builtin(subgroup_invocation_id) sid: u32) {
  let a = quadBroadcast(1u, sid);
}
