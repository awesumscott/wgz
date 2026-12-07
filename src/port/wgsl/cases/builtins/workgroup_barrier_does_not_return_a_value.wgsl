// expect: reject 3:11 builtin function 'workgroupBarrier' does not return a value
@compute @workgroup_size(1) fn main() {
  let a = workgroupBarrier();
}
