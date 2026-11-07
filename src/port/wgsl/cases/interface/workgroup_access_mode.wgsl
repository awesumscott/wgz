// expect: reject 2:1 only variables in <storage> address space may specify an access mode
var<workgroup, read_write> w: f32;
