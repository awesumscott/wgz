// expect: reject 6:32 'workgroupUniformLoad' requires argument 0 to be uniform
// naga: accept  naga has no uniformity analysis
var<workgroup> wg: array<u32, 64>;
@compute @workgroup_size(64) fn main(@builtin(local_invocation_index) li: u32) {
  let j = li * 2u;
  let a = workgroupUniformLoad(&wg[j]);
}
