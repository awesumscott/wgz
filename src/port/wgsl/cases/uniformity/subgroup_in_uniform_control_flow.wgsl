// expect: accept
// naga: reject  the oracle's device lacks the subgroups feature (and naga refuses `enable subgroups;`)
enable subgroups;
@group(0) @binding(0) var<uniform> n: u32;
@group(0) @binding(1) var<storage, read_write> out: array<u32>;
@compute @workgroup_size(64) fn main(@builtin(local_invocation_index) i: u32, @builtin(subgroup_size) ss: u32, @builtin(workgroup_id) wg: vec3u) {
  var total = 0u;
  for (var k = 0u; k < n; k++) {
    total += subgroupAdd(k);
  }
  if (ss == 4u) {
    total += subgroupAdd(i);
  }
  if (wg.x == 0u) {
    total += subgroupMax(i);
  }
  out[i] = total;
}
