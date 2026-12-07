// expect: reject 4:51 'workgroupUniformLoad' requires argument 0 to be uniform
// naga: accept  naga has no uniformity analysis
var<workgroup> wg: array<u32, 4>;
fn g(i: u32) -> u32 { return workgroupUniformLoad(&wg[i]); }
@compute @workgroup_size(4) fn main(@builtin(local_invocation_index) li: u32) {
  let a = g(li);
}
