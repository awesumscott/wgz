// expect: reject 4:11 no matching call to 'workgroupUniformLoad(ptr<function, u32, read_write>)'
@compute @workgroup_size(1) fn main() {
  var x: u32;
  let a = workgroupUniformLoad(&x);
}
