// expect: reject 4:3 ignoring return value of builtin 'subgroupAdd'
enable subgroups;
@compute @workgroup_size(1) fn main() {
  subgroupAdd(1u);
}
