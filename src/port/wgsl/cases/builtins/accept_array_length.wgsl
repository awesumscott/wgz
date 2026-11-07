// expect: accept
struct S { a: u32, b: array<vec4f> }
@group(0) @binding(0) var<storage> g: S;
@group(0) @binding(1) var<storage, read_write> h: array<u32>;
fn f() {
  let a = arrayLength(&g.b);
  let b = arrayLength(&h);
  let p = &h;
  let c = arrayLength(p);
}
