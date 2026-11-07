// expect: accept
struct S { a: f32, b: vec2f }
const K: u32 = 4;
fn f() {
  let a = 1;
  let b: f32 = 1;
  let c = vec2(1, 2.5);
  const d = 2 * K;
  const e: f32 = 3;
  var g: S;
  var h = 1u;
  var i: i32;
  var j: f32 = 2;
  var k = array<f32, 3>();
  var l: vec3<f32> = vec3(1, 2, 3);
  var m: array<(f32), 2>;
  var<function> n: i32;
  let o = &g;
  let p = (*o).b;
}
