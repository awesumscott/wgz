// expect: reject 4:11 no matching call to 'workgroupUniformLoad(u32)'
var<workgroup> x: u32;
@compute @workgroup_size(1) fn main() {
  let a = workgroupUniformLoad(x);
}
