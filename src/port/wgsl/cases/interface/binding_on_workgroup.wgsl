// expect: reject 2:13 non-resource variables must not have '@group' or '@binding' attributes
@binding(0) var<workgroup> w: f32;
