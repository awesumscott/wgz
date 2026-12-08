// expect: reject 3:38 store type of '@builtin(subgroup_size)' must be 'u32'
enable subgroups;
@compute @workgroup_size(1) fn main(@builtin(subgroup_size) n: i32) {
}
