// expect: unsupported subgroupAdd
// naga: reject  naga does not yet support the subgroups extension
// tint: reject  the oracle device lacks subgroups
enable subgroups;
@compute @workgroup_size(1) fn f() { let x = subgroupAdd(1u); }
