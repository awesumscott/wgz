// expect: unsupported workgroupBarrier
@compute @workgroup_size(1) fn f() { workgroupBarrier(); }
