// expect: reject 4:11 no matching call to 'workgroupUniformLoad(ptr<storage, u32, read_write>)'
@group(0) @binding(0) var<storage, read_write> s: u32;
@compute @workgroup_size(1) fn main() {
  let a = workgroupUniformLoad(&s);
}
