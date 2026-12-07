// expect: reject 4:33 cannot take the address of a vector component
var<workgroup> v: vec3i;
@compute @workgroup_size(1) fn main() {
  let c = workgroupUniformLoad(&v.x);
}
