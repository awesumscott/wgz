// expect: reject 8:5 'workgroupBarrier' must only be called from uniform control flow
// naga: accept  naga has no uniformity analysis
// tint: reject  the oracle device lacks shader-f16
enable f16;
var<private> p: f16;
@compute @workgroup_size(1) fn main(@builtin(local_invocation_index) i: u32) {
  if (f16(i) > p) {
    workgroupBarrier();
  }
}
