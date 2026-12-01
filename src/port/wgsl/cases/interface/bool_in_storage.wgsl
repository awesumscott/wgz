// expect: reject 2:39 type 'bool' cannot be used in address space 'storage' as it is non-host-shareable
@group(0) @binding(0) var<storage> x: array<bool>;
