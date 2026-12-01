// expect: reject 2:40 '@interpolate' can only be used with '@location'
@vertex fn vs() -> @builtin(position) @interpolate(flat) vec4f { return vec4f(); }
