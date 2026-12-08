// expect: accept
// naga: reject  the oracle's device lacks the subgroups feature (and naga refuses `enable subgroups;`)
enable subgroups;
@group(0) @binding(0) var<storage, read_write> out: array<f32>;
@compute @workgroup_size(64) fn main(@builtin(local_invocation_index) i: u32) {
  out[i] = f32(subgroupInclusiveAdd(i)) + f32(subgroupExclusiveAdd(i)) + subgroupInclusiveMul(1.0) + subgroupExclusiveMul(2.0);
  out[i + 64u] = vec3<f32>(subgroupInclusiveAdd(vec3f(1.0))).x;
}
