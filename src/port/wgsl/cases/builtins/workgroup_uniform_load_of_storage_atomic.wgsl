// expect: reject 4:10 no matching call to 'workgroupUniformLoad(ptr<storage, atomic<u32>, read_write>)'
@group(0) @binding(0) var<storage, read_write> s: atomic<u32>;
@compute @workgroup_size(1) fn main() {
 let x = workgroupUniformLoad(&s);
}
