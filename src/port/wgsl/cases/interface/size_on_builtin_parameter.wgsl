// expect: reject 2:41 '@size' is not valid for function parameters
@fragment fn fs(@builtin(front_facing) @size(4) a: bool) {}
