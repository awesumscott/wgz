// expect: reject 2:16 '@builtin(position)' cannot be used for vertex shader input
@vertex fn vs(@builtin(position) p: vec4f) -> @builtin(position) vec4f { return p; }
