// expect: reject 3:16 '@builtin(subgroup_invocation_id)' is only valid as a compute or fragment shader input
enable subgroups;
@vertex fn vs(@builtin(subgroup_invocation_id) i: u32) -> @builtin(position) vec4f {
  return vec4f(f32(i));
}
