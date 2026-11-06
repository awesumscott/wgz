// expect: reject 2:26 unresolved value 'n'
@compute @workgroup_size(n) fn f() {}
