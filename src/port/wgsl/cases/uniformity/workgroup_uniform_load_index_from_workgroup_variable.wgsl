// expect: reject 6:32 'workgroupUniformLoad' requires argument 0 to be uniform
// naga: accept  naga has no uniformity analysis
var<workgroup> wg: array<u32, 64>;
var<workgroup> k: u32;
@compute @workgroup_size(64) fn main() {
  let a = workgroupUniformLoad(&wg[k]);
}
