// expect: reject 4:11 no matching overload for 'operator - (mat2x2<abstract-float>)'
// naga: accept
// naga accepts a negated matrix.
const a = -mat2x2(1, 2, 3, 4);
