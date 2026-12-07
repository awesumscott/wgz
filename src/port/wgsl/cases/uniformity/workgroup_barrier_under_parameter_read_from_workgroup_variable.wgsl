// expect: reject 4:30 'workgroupBarrier' must only be called from uniform control flow
// naga: accept  naga has no uniformity analysis
var<workgroup> x: u32;
fn g(c: u32) { if (c > 0u) { workgroupBarrier(); } }
@compute @workgroup_size(1) fn main() {
  g(x);
}
