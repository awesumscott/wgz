// expect: accept
// naga: reject  the oracle device lacks the subgroups feature (and naga refuses `enable subgroups;`)
enable subgroups;
@compute @workgroup_size(1) fn f() { let x = subgroupAdd(1u); }
