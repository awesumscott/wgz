// expect: reject 3:23 '@builtin(subgroup_size)' is only valid as a compute or fragment shader input
enable subgroups;
@fragment fn fs() -> @builtin(subgroup_size) u32 {
  return 1u;
}
