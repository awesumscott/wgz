// expect: reject 3:18 no matching overload for 'operator + (u32, abstract-float)'
var<private> g: u32;
fn f() { let b = g + 1.0; }
