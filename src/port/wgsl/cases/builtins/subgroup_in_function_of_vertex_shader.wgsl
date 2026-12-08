// expect: reject 3:30 built-in cannot be used by vertex pipeline stage
enable subgroups;
fn g(i: u32) -> u32 { return subgroupAdd(i); }
@vertex fn vs(@builtin(vertex_index) i: u32) -> @builtin(position) vec4f {
  return vec4f(f32(g(i)));
}
