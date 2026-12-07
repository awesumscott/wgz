// expect: reject 5:26 'workgroupUniformLoad' must only be called from uniform control flow
// naga: accept  naga has no uniformity analysis
var<workgroup> x: u32;
@compute @workgroup_size(1) fn main(@builtin(local_invocation_index) li: u32) {
  if (li > 0u) { let a = workgroupUniformLoad(&x); }
}
