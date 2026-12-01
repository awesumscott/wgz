// expect: reject 2:18 Builtin depth mode 'less' cannot be used for '@builtin(front_facing)'
@fragment fn fs(@builtin(front_facing, less) p: bool) {}
