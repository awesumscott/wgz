// expect: reject 3:3 no matching call to 'workgroupBarrier(abstract-int)'
@compute @workgroup_size(1) fn main() {
  workgroupBarrier(1);
}
