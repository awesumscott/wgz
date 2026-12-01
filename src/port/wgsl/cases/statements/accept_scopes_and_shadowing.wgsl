// expect: accept
fn f(max: f32) -> f32 {
  let sin = max * 2.0;
  var a = 1;
  { var a = 2.0; a = 3.0; }
  a = 4;
  for (var a = 0u; a < 1u; a++) { var b = a; b = 2u; }
  return sin;
}
