// expect: reject 4:11 no matching call to 'workgroupUniformLoad(ptr<private, u32, read_write>)'
var<private> x: u32;
@compute @workgroup_size(1) fn main() {
  let a = workgroupUniformLoad(&x);
}
