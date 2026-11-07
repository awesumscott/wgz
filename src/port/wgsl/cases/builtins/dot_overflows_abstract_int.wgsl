// expect: reject 2:11 '9223372036854775807 * 2' cannot be represented as 'abstract-int'
const a = dot(vec2(9223372036854775807, 1), vec2(2, 2));
