// expect: reject 2:18 use of '@builtin(subgroup_size)' attribute requires enabling extension 'subgroups'
@fragment fn fs(@builtin(subgroup_size) i: u32) {}
