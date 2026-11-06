// expect: reject 2:2 workgroup_size expects at most 3 arguments, got 4
@workgroup_size(1, 2, 3, 4) fn f() {}