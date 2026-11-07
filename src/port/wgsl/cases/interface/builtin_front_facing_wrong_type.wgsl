// expect: reject 2:18 store type of '@builtin(front_facing)' must be 'bool'
@fragment fn fs(@builtin(front_facing) f: u32) {}
