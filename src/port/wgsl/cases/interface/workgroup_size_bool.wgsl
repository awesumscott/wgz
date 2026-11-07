// expect: reject 2:26 '@workgroup_size' argument must be a constant or override-expression of type 'abstract-integer', 'i32' or 'u32'
@compute @workgroup_size(true) fn main() {}
