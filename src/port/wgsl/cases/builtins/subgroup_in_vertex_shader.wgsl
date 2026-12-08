// expect: reject 4:20 built-in cannot be used by vertex pipeline stage
enable subgroups;
@vertex fn vs(@builtin(vertex_index) i: u32) -> @builtin(position) vec4f {
  return vec4f(f32(subgroupAdd(i)));
}
