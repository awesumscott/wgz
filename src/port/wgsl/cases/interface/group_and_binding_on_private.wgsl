// expect: reject 2:23 non-resource variables must not have '@group' or '@binding' attributes
@group(0) @binding(0) var<private> x: vec4f;
