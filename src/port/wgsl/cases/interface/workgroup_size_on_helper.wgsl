// expect: reject 3:2 '@workgroup_size' is only valid for compute stages
// naga: accept naga ignores the attribute on a function that is not an entry point
@workgroup_size(1) fn f() {}
