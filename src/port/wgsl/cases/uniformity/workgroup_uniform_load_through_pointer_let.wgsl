// expect: reject 6:32 'workgroupUniformLoad' requires argument 0 to be uniform
// naga: accept  naga has no uniformity analysis
var<workgroup> wg: array<u32, 4>;
@compute @workgroup_size(4) fn main(@builtin(local_invocation_index) li: u32) {
  let p = &wg[li];
  let a = workgroupUniformLoad(p);
}
