// expect: reject 2:46 cannot call built-in function 'subgroupAdd' without extension 'subgroups'
@compute @workgroup_size(1) fn f() { let x = subgroupAdd(1u); }
