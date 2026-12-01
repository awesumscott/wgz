// expect: reject 2:23 an array element type cannot contain a runtime-sized array
var<private> v: array<array<f32>, 3>;
