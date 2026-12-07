// expect: reject 6:13 'workgroupUniformLoad' must only be called from uniform control flow
// naga: accept  naga has no uniformity analysis
var<workgroup> wg: array<u32, 64>;
@compute @workgroup_size(64) fn main(@builtin(local_invocation_index) li: u32) {
  if (li > 0u) {
    let x = workgroupUniformLoad(&wg[li]);
  }
}
