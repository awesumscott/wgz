// expect: reject 2:30 cannot apply '@location' to declaration of type 'bool'
@fragment fn fs(@location(0) a: bool) {}
