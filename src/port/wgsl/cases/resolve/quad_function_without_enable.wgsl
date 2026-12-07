// expect: reject 2:46 cannot call built-in function 'quadBroadcast' without extension 'subgroups'
@compute @workgroup_size(1) fn f() { let x = quadBroadcast(1u, 0u); }
