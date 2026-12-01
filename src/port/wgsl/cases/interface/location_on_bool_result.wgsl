// expect: reject 2:11 cannot apply '@location' to declaration of type 'bool'
@fragment fn fs() -> @location(0) bool { return true; }
