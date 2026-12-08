// expect: reject 4:29 '@builtin(subgroup_invocation_id)' appears multiple times as pipeline input
enable subgroups;
struct In { @builtin(subgroup_invocation_id) a: u32 }
@compute @workgroup_size(1) fn main(in: In, @builtin(subgroup_invocation_id) b: u32) {
}
