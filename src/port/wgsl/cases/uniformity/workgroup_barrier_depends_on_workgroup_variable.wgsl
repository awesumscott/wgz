// expect: reject 5:17 'workgroupBarrier' must only be called from uniform control flow
// naga: accept  naga has no uniformity analysis
var<workgroup> x: u32;
@compute @workgroup_size(1) fn main() {
  if (x > 0u) { workgroupBarrier(); }
}
