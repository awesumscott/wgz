// expect: reject 2:11 unexpected attributes
fn f() { @workgroup_size(1) x = 1; }