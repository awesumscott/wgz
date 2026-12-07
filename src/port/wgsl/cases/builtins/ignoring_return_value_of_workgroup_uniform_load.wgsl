// expect: reject 4:3 ignoring return value of builtin 'workgroupUniformLoad'
var<workgroup> x: u32;
@compute @workgroup_size(1) fn main() {
  workgroupUniformLoad(&x);
}
