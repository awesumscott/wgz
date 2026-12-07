// expect: reject 4:11 no matching call to 'workgroupUniformLoad(ptr<workgroup, u32, read_write>, ptr<workgroup, u32, read_write>)'
var<workgroup> x: u32;
@compute @workgroup_size(1) fn main() {
  let a = workgroupUniformLoad(&x, &x);
}
