// expect: reject 2:18 '@interpolate' can only be used with '@location'
@fragment fn fs(@interpolate(flat) @builtin(front_facing) a: bool) {}
