// expect: reject 2:41 '@invariant' must be applied to a '@builtin(position)'
@fragment fn fs(@builtin(front_facing) @invariant a: bool) {}
