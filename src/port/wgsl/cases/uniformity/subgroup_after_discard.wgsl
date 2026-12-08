// expect: accept
// naga: reject  the oracle's device lacks the subgroups feature (and naga refuses `enable subgroups;`)
enable subgroups;
@fragment fn fs(@builtin(position) p: vec4f) -> @location(0) vec4f {
  if (p.x > 1.0) {
    discard;
  }
  return vec4f(f32(subgroupAdd(1u)));
}
