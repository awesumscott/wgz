// expect: reject 3:13 '@size' can only be applied to members where the member's type size can be fully determined at shader creation time
// naga: accept naga ignores the size of a runtime array member
struct S { @size(4) a: array<f32> }
@group(0) @binding(0) var<storage> x: S;
