// expect: reject 2:10 '@workgroup_size' is only valid for compute stages
@vertex @workgroup_size(1) fn vs() -> @builtin(position) vec4f { return vec4f(); }
