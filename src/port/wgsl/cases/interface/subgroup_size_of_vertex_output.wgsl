// expect: reject 3:21 '@builtin(subgroup_size)' is only valid as a compute or fragment shader input
enable subgroups;
@vertex fn vs() -> @builtin(subgroup_size) u32 {
  return 1u;
}
