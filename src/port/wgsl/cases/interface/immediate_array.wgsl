// expect: reject 4:15 arrays cannot be used in the <immediate> address space
// naga: reject  naga knows var<immediate> but not `requires immediate_address_space`
requires immediate_address_space;
struct S { a: array<vec4f, 2> }
var<immediate> c: S;
@fragment fn fs() -> @location(0) vec4f { return c.a[0]; }
